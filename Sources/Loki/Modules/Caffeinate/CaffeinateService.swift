import AppKit
import Darwin
import Foundation
import os
import IOKit.pwr_mgt

public struct CaffeinatePreset: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let shortTitle: String
    public let seconds: TimeInterval? // nil = Indefinite

    public static let all: [CaffeinatePreset] = [
        CaffeinatePreset(id: "indefinite", title: "Indefinitely", shortTitle: "Always", seconds: nil),
        CaffeinatePreset(id: "15m", title: "15 minutes", shortTitle: "15m", seconds: 15 * 60),
        CaffeinatePreset(id: "30m", title: "30 minutes", shortTitle: "30m", seconds: 30 * 60),
        CaffeinatePreset(id: "1h", title: "1 hour", shortTitle: "1h", seconds: 60 * 60),
        CaffeinatePreset(id: "2h", title: "2 hours", shortTitle: "2h", seconds: 2 * 60 * 60),
        CaffeinatePreset(id: "4h", title: "4 hours", shortTitle: "4h", seconds: 4 * 60 * 60),
        CaffeinatePreset(id: "8h", title: "8 hours", shortTitle: "8h", seconds: 8 * 60 * 60),
    ]
}

/// Keep Awake: holds IOKit power assertions (no child process) while a
/// session you started or an automatic rule wants the Mac awake.
///
/// One funnel (ai_docs/keep-awake-research.md §4.2): every input (a user
/// action, the 1 s tick, a monitor event) ends in `apply()`, which ends a
/// finished session, applies the safety stops (battery floor, Low Power
/// Mode), resolves the rules, and swaps the held assertions only when the
/// plan changes. Nothing else creates or releases assertions.
@Observable
@MainActor
public final class CaffeinateService {
    public static let shared = CaffeinateService()

    private static let log = Logger(subsystem: "com.uday.loki", category: "keepawake")
    private static let displaySleepKey = "caffeinate.preventDisplaySleep"
    private static let diskIdleKey = "caffeinate.preventDiskIdle"
    private static let systemSleepKey = "caffeinate.preventSystemSleep"
    private static let lidClosedKey = "caffeinate.preventLidCloseSleep"
    private static let timerEnabledKey = "caffeinate.timerEnabled"
    private static let timerDurationKey = "caffeinate.timerDuration"
    /// Before sessions: "on, no timer". Migrated to a `.whenTurnedOff` session.
    private static let legacyResumeKey = "caffeinate.resumeOnLaunch"
    private static let sessionKey = "caffeinate.session"
    private static let pausedKey = "caffeinate.pausedSession"
    private static let rulesKey = "caffeinate.rules"
    private static let rulesEnabledKey = "caffeinate.rulesEnabled"
    private static let batteryFloorKey = "caffeinate.batteryFloor"
    private static let stopOnLowPowerKey = "caffeinate.stopOnLowPowerMode"
    private static let menuBarCupKey = "caffeinate.showCupInMenuBar"
    /// Battery floor choices in percent; 0 = off.
    static let batteryFloorChoices = [0, 5, 10, 20]

    private let defaults: UserDefaults

    // MARK: State

    /// The session you started, if any (saved, restored after a relaunch).
    public private(set) var session: KeepAwakeSession?
    /// A session a low battery or Low Power Mode stopped, waiting to come back
    /// (saved too: the Mac may restart before it is charged).
    public private(set) var paused: KeepAwakeSession?
    /// What's keeping the Mac awake right now: the session, else a rule.
    public private(set) var holder: KeepAwakeHolder?
    public private(set) var isActive = false
    /// Why a session stopped by itself; cleared on the next start or off.
    public private(set) var lastStop: KeepAwakeStop?
    /// Rules that were holding when you turned it off (until each clears).
    public private(set) var skipped: Set<KeepAwakeRule> = []
    public private(set) var signals = KeepAwakeSignals()
    public private(set) var expiryDate: Date?
    public private(set) var remainingSeconds: TimeInterval = 0
    /// When `apply()` last ran (each tick of a timed session): the "now" the
    /// countdown words and the cup read, so views redraw as it ticks.
    public private(set) var updatedAt = Date()

    // MARK: Settings

    /// "Keep display on": the display stays on too (idle sleep is always held).
    public var preventDisplaySleep: Bool {
        didSet { defaults.set(preventDisplaySleep, forKey: Self.displaySleepKey); apply() }
    }
    /// Advanced: keep disks spinning (Apple advises against it).
    public var preventDiskIdle: Bool {
        didSet { defaults.set(preventDiskIdle, forKey: Self.diskIdleKey); apply() }
    }
    /// Advanced: `caffeinate -s`, no system sleep on the power adapter.
    public var preventSystemSleep: Bool {
        didSet { defaults.set(preventSystemSleep, forKey: Self.systemSleepKey); apply() }
    }
    /// Keep awake even when the lid is closed (without an external display),
    /// using `pmset -a disablesleep 1|0` via a one-time authorized sudoers rule.
    public var preventLidCloseSleep: Bool {
        didSet {
            defaults.set(preventLidCloseSleep, forKey: Self.lidClosedKey)
            if preventLidCloseSleep, !MLXServerController.isRunningUnderTests, !LidSleepController.isAuthorized() {
                Task { @MainActor [weak self] in
                    let ok = await LidSleepController.authorizeHelper()
                    guard let self else { return }
                    if ok {
                        self.apply()
                    } else {
                        self.preventLidCloseSleep = false
                    }
                }
                return
            }
            apply()
        }
    }
    /// The switch's default: a length (`timerDuration`) or until turned off.
    /// Changing it doesn't touch a running session.
    public var timerEnabled: Bool {
        didSet { defaults.set(timerEnabled, forKey: Self.timerEnabledKey) }
    }
    public var timerDuration: TimeInterval {
        didSet { defaults.set(timerDuration, forKey: Self.timerDurationKey) }
    }
    public private(set) var rules: [KeepAwakeRule] {
        didSet { saveRules(); apply() }
    }
    /// One switch pauses every rule.
    public var rulesEnabled: Bool {
        didSet { defaults.set(rulesEnabled, forKey: Self.rulesEnabledKey); apply() }
    }
    /// On battery, stop at or below this percent (0 = off).
    public var batteryFloor: Int {
        didSet { defaults.set(batteryFloor, forKey: Self.batteryFloorKey); apply() }
    }
    public var stopOnLowPowerMode: Bool {
        didSet { defaults.set(stopOnLowPowerMode, forKey: Self.stopOnLowPowerKey); apply() }
    }
    public var showsCupInMenuBar: Bool {
        didSet { defaults.set(showsCupInMenuBar, forKey: Self.menuBarCupKey); onChange?() }
    }

    /// The page's drafts for "Custom length" and "Until" (not saved).
    public var customMinutes = 90
    public var untilTime = Date().addingTimeInterval(3600)

    /// Called after every apply (the menu bar cup redraws).
    @ObservationIgnored var onChange: (() -> Void)?

    @ObservationIgnored private var held: [IOPMAssertionID] = []
    @ObservationIgnored private var heldPlan = KeepAwakePolicy.Plan()
    @ObservationIgnored private let monitor = KeepAwakeMonitor()
    @ObservationIgnored private var tickTimer: Timer?
    @ObservationIgnored private var savedSession: KeepAwakeSession?
    @ObservationIgnored private var hasRestored = false

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.preventDisplaySleep = defaults.object(forKey: Self.displaySleepKey) as? Bool ?? true
        self.preventDiskIdle = defaults.object(forKey: Self.diskIdleKey) as? Bool ?? false
        self.preventSystemSleep = defaults.object(forKey: Self.systemSleepKey) as? Bool ?? false
        self.preventLidCloseSleep = defaults.object(forKey: Self.lidClosedKey) as? Bool ?? false
        self.timerEnabled = defaults.object(forKey: Self.timerEnabledKey) as? Bool ?? false
        let savedDuration = defaults.double(forKey: Self.timerDurationKey)
        self.timerDuration = savedDuration > 0 ? savedDuration : 3600
        self.rules = defaults.data(forKey: Self.rulesKey).flatMap { try? JSONDecoder().decode([KeepAwakeRule].self, from: $0) } ?? []
        self.rulesEnabled = defaults.object(forKey: Self.rulesEnabledKey) as? Bool ?? true
        self.batteryFloor = defaults.object(forKey: Self.batteryFloorKey) as? Int ?? 10
        self.stopOnLowPowerMode = defaults.object(forKey: Self.stopOnLowPowerKey) as? Bool ?? true
        self.showsCupInMenuBar = defaults.object(forKey: Self.menuBarCupKey) as? Bool ?? false
        signals = monitor.refresh()
        monitor.onChange = { [weak self] signals in
            self?.signals = signals
            self?.apply()
        }
    }

    // MARK: - Controls

    public func toggle() {
        setActive(!isActive)
    }

    /// ⌥K: a hidden gesture, so it says what it did (design system §5).
    func toggleFromShortcut() {
        toggle()
        FeedbackPill.shared.show(KeepAwakeText.feedback(holder), symbol: isActive ? "cup.and.saucer.fill" : "cup.and.saucer",
                                 tint: UI.caffeinateAccent)
    }

    /// On: a session with the default length. Off: ends the session and
    /// skips each rule holding now until it clears (off always wins).
    public func setActive(_ active: Bool) {
        if active {
            start(timerEnabled && timerDuration > 0 ? .at(Date().addingTimeInterval(timerDuration), showsClock: false) : .whenTurnedOff)
        } else {
            if !monitor.isRunning { signals = monitor.refresh() }
            skipped = KeepAwakeFunnel.skipsForOff(funnelSettings, signals: signals)
            session = nil
            paused = nil
            lastStop = nil
            apply()
        }
    }

    /// Starts a session (a length, a time, an app), replacing a running one.
    public func start(_ end: KeepAwakeEnd) {
        signals = monitor.refresh()
        var end = end
        if case .whenAppQuits(let id, _) = end {
            // Only a running app can be waited on; take its real name.
            guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == id }) else { return }
            end = .whenAppQuits(bundleID: id, name: app.localizedName ?? id)
        }
        session = KeepAwakeSession(startedAt: Date(), end: end,
                                   startedBelowFloor: KeepAwakeSafety.isBelowFloor(signals: signals, floor: batteryFloor),
                                   startedInLowPowerMode: signals.lowPowerMode)
        skipped = []
        paused = nil
        lastStop = nil
        apply()
    }

    /// A `loki://keep-awake/…` link. A link that launches Loki arrives before
    /// `applicationDidFinishLaunching`, so the saved session is restored
    /// first: "off" must end it, not be undone by the restore a moment later.
    func handle(_ command: KeepAwakeURL.Command) {
        restoreAfterLaunch()
        switch command {
        case .on(let end?): start(end)
        case .on(nil): setActive(true)
        case .off: setActive(false)
        case .toggle: toggle()
        }
    }

    /// Picks the default length (`nil` = until turned off) and, if asked,
    /// starts a session with it now (replacing a running one).
    public func selectPreset(_ seconds: TimeInterval?, activateImmediately: Bool = false) {
        if let seconds {
            timerDuration = seconds
            timerEnabled = true
        } else {
            timerEnabled = false
        }
        if activateImmediately { setActive(true) }
    }

    public func isPresetSelected(_ seconds: TimeInterval?) -> Bool {
        if let seconds {
            return timerEnabled && abs(timerDuration - seconds) < 0.5
        }
        return !timerEnabled
    }

    public func addRule(_ rule: KeepAwakeRule) {
        guard !rules.contains(rule) else { return }
        rules.append(rule)
    }

    public func removeRule(_ rule: KeepAwakeRule) {
        rules.removeAll { $0 == rule }
    }

    /// Launch: a session that would still be running comes back (until
    /// turned off, a length whose end is ahead, an app that's running).
    /// Runs once; later calls do nothing.
    public func restoreAfterLaunch() {
        guard !hasRestored else { return }
        hasRestored = true
        signals = monitor.refresh()
        let stored = defaults.data(forKey: Self.sessionKey).flatMap { try? JSONDecoder().decode(KeepAwakeSession.self, from: $0) }
        savedSession = stored                      // what's on disk, so an expired one is removed below
        paused = defaults.data(forKey: Self.pausedKey).flatMap { try? JSONDecoder().decode(KeepAwakeSession.self, from: $0) }
        var saved = stored
        if saved == nil, defaults.bool(forKey: Self.legacyResumeKey) {
            // Started "now" as far as the safety stops go: Low Power Mode or a
            // low battery that's already on mustn't end it at once.
            saved = KeepAwakeSession(startedAt: Date(), end: .whenTurnedOff,
                                     startedBelowFloor: KeepAwakeSafety.isBelowFloor(signals: signals, floor: batteryFloor),
                                     startedInLowPowerMode: signals.lowPowerMode)
        }
        defaults.removeObject(forKey: Self.legacyResumeKey)
        if let saved, KeepAwakePolicy.shouldRestore(saved, now: Date(), runningBundleIDs: signals.runningBundleIDs) {
            session = saved
        } else {
            session = nil
        }
        apply()
        Self.log.notice("launch: saved session \(stored != nil) · running after restore \(self.session != nil)")
        // Crash fail-safe: if a previous session left `SleepDisabled=1` and
        // Keep Awake is not currently holding lid sleep, reset it immediately.
        if !heldPlan.disableLidSleep {
            LidSleepController.ensureResetOnLaunch()
        }
    }

    // MARK: - The funnel

    private var funnelSettings: KeepAwakeFunnel.Settings {
        KeepAwakeFunnel.Settings(rules: rules, rulesEnabled: rulesEnabled, floor: batteryFloor, stopOnLowPowerMode: stopOnLowPowerMode)
    }

    func apply(now: Date = Date()) {
        // While nothing watches the OS the signals are stale (a display
        // plugged in since): read them now, before a rule is judged on them.
        if !monitor.isRunning { signals = monitor.refresh() }
        // 1–2. End a session that's done or stopped; resolve the rules.
        let next = KeepAwakeFunnel.step(.init(session: session, skipped: skipped, lastStop: lastStop, holder: holder, paused: paused),
                                        funnelSettings, signals: signals, now: now)
        if session != next.session { session = next.session }
        if paused != next.paused {
            paused = next.paused
            Self.log.notice("session \(next.paused != nil ? "paused, waiting for power" : next.session != nil ? "back on" : "no longer waiting", privacy: .public)")
        }
        if skipped != next.skipped { skipped = next.skipped }
        if lastStop != next.lastStop {
            lastStop = next.lastStop
            // Leave why in the log: a stop shows on screen only until Loki closes.
            if let stop = next.lastStop {
                Self.log.notice("stopped: \(String(describing: stop), privacy: .public) · on adapter \(self.signals.onPowerAdapter) · battery \(self.signals.batteryPercent ?? -1) · Low Power Mode \(self.signals.lowPowerMode)")
            }
        }
        if holder != next.holder { holder = next.holder }
        let newHolder = next.holder
        // 3. Assertions: swapped only when the plan changes.
        let plan = KeepAwakePolicy.plan(holder: newHolder, signals: signals, keepDisplayOn: preventDisplaySleep,
                                        disk: preventDiskIdle, acSystem: preventSystemSleep,
                                        allowLidClosed: preventLidCloseSleep, now: now)
        if plan != heldPlan { hold(plan, now: now) }
        let active = newHolder != nil && (plan.types.isEmpty || !held.isEmpty)
        if isActive != active { isActive = active }
        // 4. Countdown, ticking, watching, saving.
        let end = session?.endDate
        if expiryDate != end { expiryDate = end }
        remainingSeconds = end.map { max(0, $0.timeIntervalSince(now)) } ?? 0
        updatedAt = now
        updateTicker()
        updateMonitor()
        saveSession()
        onChange?()
    }

    private func hold(_ plan: KeepAwakePolicy.Plan, now: Date) {
        releaseAssertions()
        let timeout = plan.timeout(now: now)
        for type in plan.types {
            var id: IOPMAssertionID = 0
            // The timeout is a backstop: powerd lets go about on time even if
            // Loki hangs or App Nap delays the tick.
            let result = IOPMAssertionCreateWithDescription(type as CFString, plan.name as CFString, nil, nil, nil, timeout,
                                                            timeout > 0 ? "TimeoutActionRelease" as CFString : nil, &id)
            if result == kIOReturnSuccess { held.append(id) }
        }
        if plan.disableLidSleep {
            LidSleepController.setLidSleepDisabled(true)
        }
        heldPlan = plan
    }

    /// Lets go of what's held (quitting). The session stays saved, so it
    /// comes back at the next launch.
    public func releaseAssertions() {
        for id in held { IOPMAssertionRelease(id) }
        held.removeAll()
        if heldPlan.disableLidSleep {
            LidSleepController.setLidSleepDisabled(false)
        }
        heldPlan = KeepAwakePolicy.Plan()
    }

    /// Ticks once a second, only while a session has an end.
    private func updateTicker() {
        guard session?.endDate != nil else {
            tickTimer?.invalidate()
            tickTimer = nil
            return
        }
        guard tickTimer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.apply() }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    /// The OS watchers run only while a session or a rule needs them.
    private func updateMonitor() {
        let needed = session != nil || paused != nil || (rulesEnabled && !rules.isEmpty)
        if needed && !monitor.isRunning {
            monitor.start()
            signals = monitor.signals
        } else if !needed && monitor.isRunning {
            monitor.stop()
        }
        monitor.watchesAgents = monitor.isRunning && rulesEnabled && rules.contains(.agentsWorking)
    }

    private func saveSession() {
        if let paused, let data = try? JSONEncoder().encode(paused) {
            if defaults.data(forKey: Self.pausedKey) != data { defaults.set(data, forKey: Self.pausedKey) }
        } else if defaults.object(forKey: Self.pausedKey) != nil {
            defaults.removeObject(forKey: Self.pausedKey)
        }
        guard session != savedSession else { return }
        savedSession = session
        if let session, let data = try? JSONEncoder().encode(session) {
            defaults.set(data, forKey: Self.sessionKey)
        } else {
            defaults.removeObject(forKey: Self.sessionKey)
        }
    }

    private func saveRules() {
        if let data = try? JSONEncoder().encode(rules) { defaults.set(data, forKey: Self.rulesKey) }
    }

    // MARK: - Words (one source for every surface)

    /// The rule an off is skipping, if any ("Off · skipping Xcode").
    public var skippingRule: KeepAwakeRule? {
        rules.first { skipped.contains($0) }
    }

    public var tileText: String {
        KeepAwakeText.tile(holder, skipping: skippingRule, lastStop: lastStop, paused: paused != nil, now: updatedAt, agents: signals.workingAgents)
    }

    public var sidebarText: String {
        KeepAwakeText.sidebar(holder, now: updatedAt)
    }

    public var statusSummary: String { tileText }

    /// "Claude Code needs you" while an agent waits on a question or an
    /// approval; nil otherwise.
    public var waitingText: String? { KeepAwakeText.waitingWords(signals.waitingAgents) }

    /// One read of who is waiting, when a surface showing it opens. Starts no timer.
    public func refreshWaitingAgents() async {
        await monitor.peekWaitingAgentsInBackground()
    }

    public var menuTitle: String {
        isActive ? "Keep Awake · " + tileText : "Keep Awake"
    }

    /// The assertion types the settings hold (screen unlocked).
    public var selectedAssertionTypes: [String] {
        KeepAwakePolicy.types(keepDisplayOn: preventDisplaySleep, disk: preventDiskIdle,
                              acSystem: preventSystemSleep, screenLocked: false)
    }

    /// No battery (a desktop): the battery floor is hidden.
    public var hasBattery: Bool { signals.batteryPercent != nil }

    // MARK: - Formatting

    nonisolated public static func formatCompact(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval.rounded(.up)))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        // "m:ss" under an hour, "1h 05m" from one hour: a bare "1:00" read as
        // both one hour and one minute (ISSUE-011).
        return h > 0 ? String(format: "%dh %02dm", h, m) : String(format: "%d:%02d", m, s)
    }

    nonisolated public static func formatFull(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval.rounded(.up)))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

/// Manages closed-lid sleep prevention (`pmset -a disablesleep 1|0`) via a
/// narrowly-scoped `/etc/sudoers.d/loki-keepawake` rule authorized once by the user.
enum LidSleepController {
    static let sudoersPath = "/etc/sudoers.d/loki-keepawake"

    /// Exact sudoers line allowing only `pmset -a disablesleep 0|1` without a password.
    static let sudoersRule = "%admin ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1\n"

    static func isAuthorized() -> Bool {
        guard let metadata = authorizationFileMetadata(at: sudoersPath) else { return false }
        return isAuthorized(isRegularFile: metadata.isRegularFile, ownerUID: metadata.ownerUID,
                            groupGID: metadata.groupGID, permissions: metadata.permissions)
    }

    static func isAuthorized(
        isRegularFile: Bool, ownerUID: uid_t, groupGID: gid_t, permissions: mode_t
    ) -> Bool {
        isRegularFile && ownerUID == 0 && groupGID == 0 && permissions == 0o440
    }

    private static func authorizationFileMetadata(at path: String) -> (isRegularFile: Bool, ownerUID: uid_t, groupGID: gid_t, permissions: mode_t)? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return ((info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), info.st_uid, info.st_gid,
                info.st_mode & 0o777)
    }

    /// Prompts once via macOS admin authentication to install `/etc/sudoers.d/loki-keepawake`.
    static func authorizeHelper() async -> Bool {
        if isAuthorized() { return true }
        return await Task.detached {
            // The draft is made in /etc (root only), never at a fixed name in /tmp,
            // where another program could plant a link for root to write through.
            let cmd = "T=$(/usr/bin/mktemp /private/etc/loki-keepawake.XXXXXX) && printf '%s\\n' '\(sudoersRule.trimmingCharacters(in: .newlines))' > $T && /usr/sbin/chown root:wheel $T && /bin/chmod 0440 $T && /usr/sbin/visudo -cf $T && /bin/mv $T \(sudoersPath) || { /bin/rm -f $T; exit 1; }"
            let appleScript = "do shell script \"\(cmd)\" with administrator privileges"
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-e", appleScript]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                proc.waitUntilExit()
                return proc.terminationStatus == 0
            } catch {
                return false
            }
        }.value
    }

    static func setLidSleepDisabled(_ disabled: Bool) {
        guard !MLXServerController.isRunningUnderTests else { return }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        proc.arguments = ["-n", "/usr/bin/pmset", "-a", "disablesleep", disabled ? "1" : "0"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
        proc.waitUntilExit()
    }

    /// Crash fail-safe on launch: if `/etc/sudoers.d/loki-keepawake` is installed,
    /// ensure `disablesleep` is reset to `0` whenever Keep Awake is not holding it.
    static func ensureResetOnLaunch() {
        guard !MLXServerController.isRunningUnderTests, FileManager.default.fileExists(atPath: sudoersPath) else { return }
        setLidSleepDisabled(false)
    }

    /// Removes `/etc/sudoers.d/loki-keepawake` and resets `pmset -a disablesleep 0`.
    static func revokeHelper() async -> Bool {
        setLidSleepDisabled(false)
        guard FileManager.default.fileExists(atPath: sudoersPath) else { return true }
        return await Task.detached {
            let cmd = "/usr/bin/pmset -a disablesleep 0 && /bin/rm -f \(sudoersPath)"
            let appleScript = "do shell script \"\(cmd)\" with administrator privileges"
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-e", appleScript]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                proc.waitUntilExit()
                return proc.terminationStatus == 0
            } catch {
                return false
            }
        }.value
    }
}
