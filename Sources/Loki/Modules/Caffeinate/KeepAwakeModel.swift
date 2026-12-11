import Foundation
import IOKit.ps
import IOKit.pwr_mgt

// Keep Awake's rules as pure values (ai_docs/keep-awake-research.md §4):
// what keeps the Mac awake right now, what that holds, when it stops, and
// how it's worded. CaffeinateService feeds these and applies the result.

/// When a manual session ends.
public enum KeepAwakeEnd: Codable, Equatable, Sendable {
    case whenTurnedOff
    /// A length (countdown) or "until 5:30 PM": `showsClock` picks the label.
    case at(Date, showsClock: Bool)
    case whenAppQuits(bundleID: String, name: String)
}

/// A session you started (the switch, a length, a time, an app).
public struct KeepAwakeSession: Codable, Equatable, Sendable {
    public var startedAt: Date
    public var end: KeepAwakeEnd
    /// Started at or below the battery floor: the floor doesn't stop it.
    var startedBelowFloor = false
    /// Started in Low Power Mode: only a switch *to* it stops a session.
    var startedInLowPowerMode = false

    public init(startedAt: Date, end: KeepAwakeEnd, startedBelowFloor: Bool = false, startedInLowPowerMode: Bool = false) {
        self.startedAt = startedAt
        self.end = end
        self.startedBelowFloor = startedBelowFloor
        self.startedInLowPowerMode = startedInLowPowerMode
    }

    public var endDate: Date? {
        if case .at(let date, _) = end { return date }
        return nil
    }
}

/// An automatic rule: keeps the Mac awake while it holds.
public enum KeepAwakeRule: Codable, Hashable, Identifiable, Sendable {
    case appRunning(bundleID: String, name: String)
    case appInFront(bundleID: String, name: String)
    case externalDisplay
    case powerAdapter
    /// Claude Code or Codex working on a turn (not waiting for you).
    case agentsWorking

    public var id: String {
        switch self {
        case .appRunning(let id, _): return "running:" + id
        case .appInFront(let id, _): return "front:" + id
        case .externalDisplay: return "display"
        case .powerAdapter: return "power"
        case .agentsWorking: return "agents"
        }
    }
}

/// What's keeping the Mac awake.
public enum KeepAwakeHolder: Equatable, Sendable {
    case session(KeepAwakeSession)
    case rule(KeepAwakeRule)
}

/// Why a session stopped by itself (shown until the next start).
public enum KeepAwakeStop: Equatable, Sendable {
    case battery(Int)
    case lowPowerMode
    case thermal
    case appQuit(String)
}

/// What the Mac is doing, as the monitor last saw it.
public struct KeepAwakeSignals: Equatable, Sendable {
    public var runningBundleIDs: Set<String> = []
    public var frontmostBundleID: String?
    public var externalDisplays = 0
    public var onPowerAdapter = true
    /// nil: no internal battery (a desktop).
    public var batteryPercent: Int?
    public var lowPowerMode = false
    /// True when `ProcessInfo.processInfo.thermalState` is `.serious` or `.critical`.
    public var thermalSerious = false
    public var screenLocked = false
    /// False while another user is switched in.
    public var userSessionActive = true
    /// AI agents working now, by name (read only while their rule is on).
    public var workingAgents: [String] = []
    /// AI agents stopped on a question or an approval for you, by name.
    /// Read with `workingAgents`, plus once when a Keep Awake surface opens.
    public var waitingAgents: [String] = []

    public init() {}

    /// Percent and power source from `IOPSGetPowerSourceDescription` dictionaries.
    static func battery(descriptions: [[String: Any]], providing: String?) -> (percent: Int?, onPowerAdapter: Bool) {
        let battery = descriptions.first { ($0[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType }
        var percent: Int?
        if let battery, let current = battery[kIOPSCurrentCapacityKey] as? Int,
           let max = battery[kIOPSMaxCapacityKey] as? Int, max > 0 {
            percent = Int((Double(current) / Double(max) * 100).rounded())
        }
        return (percent, providing != kIOPMBatteryPowerKey)
    }

    /// External displays from each online display's built-in flag (mirrored ones count).
    static func externalDisplayCount(_ builtinFlags: [Bool]) -> Int {
        builtinFlags.filter { !$0 }.count
    }
}

enum KeepAwakePolicy {
    enum Outcome: Equatable { case running, timeUp, appQuit(String) }

    static func outcome(_ session: KeepAwakeSession, signals: KeepAwakeSignals, now: Date) -> Outcome {
        switch session.end {
        case .whenTurnedOff: return .running
        case .at(let end, _): return now >= end ? .timeUp : .running
        case .whenAppQuits(let id, let name): return signals.runningBundleIDs.contains(id) ? .running : .appQuit(name)
        }
    }

    /// The assertions to hold. Equal plans mean nothing to re-create (the
    /// timeout is computed at creation from `end`, so it doesn't count).
    struct Plan: Equatable {
        var types: [String] = []
        var name = ""
        var end: Date?
        /// True when `pmset -a disablesleep 1` should be held so background
        /// tasks and AI agents continue running even with the lid closed.
        var disableLidSleep = false

        /// Seconds for the assertion's own timeout: a backstop a minute past
        /// the end, so the Mac sleeps on time even if Loki hangs. 0 = none.
        func timeout(now: Date) -> TimeInterval {
            guard let end else { return 0 }
            return max(1, end.timeIntervalSince(now)) + 60
        }
    }

    static let idle = kIOPMAssertionTypePreventUserIdleSystemSleep as String
    static let display = kIOPMAssertionTypePreventUserIdleDisplaySleep as String
    static let disk = kIOPMAssertPreventDiskIdle as String
    static let system = kIOPMAssertionTypePreventSystemSleep as String

    /// Idle sleep always; the display while "Keep display on" is on and the
    /// screen is unlocked (a locked Mac shouldn't light its screen all
    /// night); the Advanced extras; nothing while another user is in.
    static func types(keepDisplayOn: Bool, disk: Bool, acSystem: Bool, screenLocked: Bool) -> [String] {
        var types = [idle]
        if keepDisplayOn && !screenLocked { types.append(display) }
        if disk { types.append(Self.disk) }
        if acSystem { types.append(system) }
        return types
    }

    static func plan(holder: KeepAwakeHolder?, signals: KeepAwakeSignals, keepDisplayOn: Bool,
                     disk: Bool, acSystem: Bool, allowLidClosed: Bool = false, now: Date) -> Plan {
        guard let holder, signals.userSessionActive else { return Plan() }
        var end: Date?
        if case .session(let session) = holder { end = session.endDate }
        // An agent working needs the Mac awake, not the screen lit (as Claude
        // Code's own `caffeinate -i` and Codex do).
        let display = keepDisplayOn && holder != .rule(.agentsWorking)
        return Plan(types: types(keepDisplayOn: display, disk: disk, acSystem: acSystem, screenLocked: signals.screenLocked),
                    name: KeepAwakeText.assertionName(holder), end: end,
                    disableLidSleep: allowLidClosed && !signals.thermalSerious)
    }

    /// After a relaunch: back on while it would still be running.
    static func shouldRestore(_ session: KeepAwakeSession, now: Date, runningBundleIDs: Set<String>) -> Bool {
        switch session.end {
        case .whenTurnedOff: return true
        case .at(let end, _): return end > now
        case .whenAppQuits(let id, _): return runningBundleIDs.contains(id)
        }
    }

    /// "Until 9:00": the next 9:00 (asked at 22:00, that's tomorrow).
    static func untilDate(hour: Int, minute: Int, now: Date, calendar: Calendar = .current) -> Date? {
        guard (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
        return calendar.nextDate(after: now, matching: DateComponents(hour: hour, minute: minute, second: 0),
                                 matchingPolicy: .nextTime)
    }

    /// How full the cup is: 0 off, 1 until turned off / while held, else
    /// the share of the session still to run (right after a relaunch too).
    static func cupLevel(_ holder: KeepAwakeHolder?, now: Date) -> Double {
        guard let holder else { return 0 }
        guard case .session(let session) = holder, let end = session.endDate else { return 1 }
        let total = end.timeIntervalSince(session.startedAt)
        guard total > 0 else { return 0 }
        return min(1, max(0, end.timeIntervalSince(now) / total))
    }

    /// Kept full by something else (an app or a rule): the cup's stream.
    static func isTopped(_ holder: KeepAwakeHolder?) -> Bool {
        switch holder {
        case .rule: return true
        case .session(let session):
            if case .whenAppQuits = session.end { return true }
            return false
        case nil: return false
        }
    }
}

enum KeepAwakeSafety {
    /// Whether thermal pressure, the battery floor or Low Power Mode ends this session.
    static func stop(session: KeepAwakeSession, signals: KeepAwakeSignals, floor: Int, stopOnLowPowerMode: Bool) -> KeepAwakeStop? {
        if signals.thermalSerious {
            return .thermal
        }
        if floor > 0, !signals.onPowerAdapter, let percent = signals.batteryPercent, percent <= floor,
           !session.startedBelowFloor {
            return .battery(percent)
        }
        if stopOnLowPowerMode, lowPowerModeOnBattery(signals), !session.startedInLowPowerMode {
            return .lowPowerMode
        }
        return nil
    }

    /// Low Power Mode is a battery stop: on the power adapter nothing drains
    /// (some Macs run in Low Power Mode on AC too, and rules must still hold).
    static func lowPowerModeOnBattery(_ signals: KeepAwakeSignals) -> Bool {
        signals.lowPowerMode && !signals.onPowerAdapter
    }

    static func isBelowFloor(signals: KeepAwakeSignals, floor: Int) -> Bool {
        guard floor > 0, !signals.onPowerAdapter, let percent = signals.batteryPercent else { return false }
        return percent <= floor
    }

    /// Rules never hold when the Mac is running hot, on a low battery, or in Low Power Mode on battery.
    static func vetoesRules(signals: KeepAwakeSignals, floor: Int, stopOnLowPowerMode: Bool) -> Bool {
        signals.thermalSerious || isBelowFloor(signals: signals, floor: floor) || (stopOnLowPowerMode && lowPowerModeOnBattery(signals))
    }
}

enum KeepAwakeRules {
    static func holds(_ rule: KeepAwakeRule, signals: KeepAwakeSignals) -> Bool {
        switch rule {
        case .appRunning(let id, _): return signals.runningBundleIDs.contains(id)
        case .appInFront(let id, _): return signals.frontmostBundleID == id
        case .externalDisplay: return signals.externalDisplays > 0
        case .powerAdapter: return signals.onPowerAdapter && signals.batteryPercent != nil   // a desktop is always "on power"
        case .agentsWorking: return !signals.workingAgents.isEmpty
        }
    }

    /// Rules holding now, in list order (any one keeps the Mac awake).
    static func holding(_ rules: [KeepAwakeRule], signals: KeepAwakeSignals, vetoed: Bool) -> [KeepAwakeRule] {
        vetoed ? [] : rules.filter { holds($0, signals: signals) }
    }

    /// The rule keeping the Mac awake, and the skip set after this check. A
    /// rule that was holding when you turned Keep Awake off stays skipped
    /// while it keeps holding, and fires again once it has cleared and comes
    /// back (GNOME Caffeine's rule; without it, off could never win).
    static func resolve(holding: [KeepAwakeRule], skipped: Set<KeepAwakeRule>) -> (rule: KeepAwakeRule?, skipped: Set<KeepAwakeRule>) {
        let stillSkipped = skipped.intersection(holding)
        let active = holding.filter { !stillSkipped.contains($0) }
        // `.agentsWorking` holds idle sleep only; if any display-keeping rule
        // holds at the same time, prefer it so "Keep display on" is honored.
        let chosen = active.first { $0 != .agentsWorking } ?? active.first
        return (chosen, stillSkipped)
    }
}

/// Whether an AI agent is working on a turn, from the state the agents
/// write themselves (ai_docs/keep-awake-research.md §2.19). CPU, network
/// and "process running" all read the same while an agent waits on the
/// model and while it sits idle at the prompt, so they're not used.
enum KeepAwakeAgents {
    static let claude = "Claude Code"
    static let codex = "Codex"
    /// Still "working" this long after last seen working: covers the gaps
    /// between automatic turns and a status that flips busy → idle → busy.
    static let grace: TimeInterval = 120
    static let pollInterval: TimeInterval = 10

    /// One `~/.claude/sessions/<pid>.json`: working while `busy` and that
    /// exact process is alive (same pid and start time, so a reused pid
    /// never counts). `busy` is never timed out: one turn can run for hours.
    static func claudeWorking(status: String?, pidDomain: String?, procStart: String?, liveStart: Date?) -> Bool {
        guard status == "busy", pidDomain == nil || pidDomain == "darwin", let liveStart else { return false }
        guard let procStart, let started = parseProcStart(procStart) else { return true }
        return abs(started.timeIntervalSince(liveStart)) <= 2
    }

    /// The same session file, stopped on a permission prompt or a question
    /// (`waiting`) by that exact live process.
    static func claudeWaiting(status: String?, pidDomain: String?, procStart: String?, liveStart: Date?) -> Bool {
        guard status == "waiting" else { return false }
        return claudeWorking(status: "busy", pidDomain: pidDomain, procStart: procStart, liveStart: liveStart)
    }

    /// Codex events that stop a turn until you answer (best effort: only what
    /// the rollout records).
    static let codexWaitMarkers = [
        #""type":"exec_approval_request""#,
        #""type":"apply_patch_approval_request""#,
        #""type":"request_user_input""#,
        #""type":"elicitation_request""#,
    ]
    /// Anything after the request means it was answered or the turn moved on.
    static let codexProgressMarkers = [
        #""type":"exec_command_begin""#,
        #""type":"exec_command_end""#,
        #""type":"patch_apply_begin""#,
        #""type":"patch_apply_end""#,
        #""type":"user_message""#,
        #""type":"agent_message""#,
        #""type":"task_complete""#,
        #""type":"turn_aborted""#,
    ]

    /// A Codex turn that is open and whose last event is a request for you.
    static func codexWaiting(tail: String) -> Bool {
        guard codexTurnOpen(tail: tail) else { return false }
        let request = codexWaitMarkers.compactMap { tail.range(of: $0, options: .backwards)?.lowerBound }.max()
        guard let request else { return false }
        return codexProgressMarkers.allSatisfy { marker in
            guard let later = tail.range(of: marker, options: .backwards) else { return true }
            return later.lowerBound < request
        }
    }

    /// "Fri Oct 23 11:21:49 2026" (UTC, `ps -o lstart` style; the day may be space-padded).
    static func parseProcStart(_ text: String) -> Date? {
        let collapsed = text.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        return formatter.date(from: collapsed)
    }

    /// The end of a Codex rollout file: a turn is open while its last
    /// `task_started` comes after the last `task_complete` and `turn_aborted`.
    static func codexTurnOpen(tail: String) -> Bool {
        guard let started = tail.range(of: #""type":"task_started""#, options: .backwards) else { return false }
        return [#""type":"task_complete""#, #""type":"turn_aborted""#].allSatisfy { marker in
            guard let ended = tail.range(of: marker, options: .backwards) else { return true }
            return ended.lowerBound < started.lowerBound
        }
    }

    /// A turn so long that the scanned end of the rollout (`scanned` bytes, the
    /// most the monitor reads) holds no start or end at all: open while Codex
    /// is still writing to the file, so Keep Awake doesn't let go mid-turn.
    static func codexLongTurnOpen(tail: String, scanned: Int, sinceWrite: TimeInterval, grace: TimeInterval = grace) -> Bool {
        tail.utf8.count >= scanned && sinceWrite <= grace
            && ![#""type":"task_started""#, #""type":"task_complete""#, #""type":"turn_aborted""#].contains { tail.contains($0) }
    }

    /// Agents seen working within the grace, by name.
    static func working(lastSeen: [String: Date], now: Date, grace: TimeInterval = grace) -> [String] {
        lastSeen.filter { now.timeIntervalSince($0.value) <= grace }.keys.sorted()
    }
}

/// One pass of `CaffeinateService.apply()`'s decisions, everything but the
/// assertions: end a finished session, apply the safety stops, resolve the
/// rules. Pure, so every ordering question is testable.
enum KeepAwakeFunnel {
    struct State: Equatable {
        var session: KeepAwakeSession?
        var skipped: Set<KeepAwakeRule> = []
        var lastStop: KeepAwakeStop?
        var holder: KeepAwakeHolder?
        /// A session a low battery or Low Power Mode stopped: it holds nothing
        /// and comes back when that stop no longer applies.
        var paused: KeepAwakeSession?
    }

    struct Settings {
        var rules: [KeepAwakeRule]
        var rulesEnabled: Bool
        var floor: Int
        var stopOnLowPowerMode: Bool
    }

    static func step(_ state: State, _ settings: Settings, signals: KeepAwakeSignals, now: Date) -> State {
        var next = state
        if var current = next.session {
            // "Started in Low Power Mode" lasts only while it stays on, so a
            // later switch to on still stops the session (KeepingYouAwake).
            if current.startedInLowPowerMode && !signals.lowPowerMode {
                current.startedInLowPowerMode = false
                next.session = current
            }
            switch KeepAwakePolicy.outcome(current, signals: signals, now: now) {
            case .running:
                if let stop = KeepAwakeSafety.stop(session: current, signals: signals, floor: settings.floor,
                                                   stopOnLowPowerMode: settings.stopOnLowPowerMode) {
                    next.session = nil
                    next.lastStop = stop
                    // Battery stops pass (plug in): the session waits. Heat ends it.
                    next.paused = stop == .thermal ? nil : current
                }
            case .timeUp:
                next.session = nil
            case .appQuit(let name):
                next.session = nil
                next.lastStop = .appQuit(name)
            }
        }
        if next.session == nil, let waiting = next.paused {
            switch KeepAwakePolicy.outcome(waiting, signals: signals, now: now) {
            case .running:
                if KeepAwakeSafety.stop(session: waiting, signals: signals, floor: settings.floor,
                                        stopOnLowPowerMode: settings.stopOnLowPowerMode) == nil {
                    next.session = waiting
                    next.paused = nil
                    next.lastStop = nil
                }
            case .timeUp, .appQuit:
                next.paused = nil
            }
        }
        // Skips follow each rule's own condition: a veto (low battery, Low
        // Power Mode) hides a rule but doesn't clear it, so off still wins after.
        let vetoed = KeepAwakeSafety.vetoesRules(signals: signals, floor: settings.floor,
                                                 stopOnLowPowerMode: settings.stopOnLowPowerMode)
        let holding = settings.rulesEnabled ? KeepAwakeRules.holding(settings.rules, signals: signals, vetoed: false) : []
        let resolved = KeepAwakeRules.resolve(holding: holding, skipped: next.skipped)
        next.skipped = resolved.skipped
        next.holder = next.session.map(KeepAwakeHolder.session) ?? (vetoed ? nil : resolved.rule).map(KeepAwakeHolder.rule)
        // A rule holding now: an old "Stopped · …" mustn't come back when it clears.
        if case .rule? = next.holder { next.lastStop = nil }
        return next
    }

    /// Off: every rule holding now (veto or not) is skipped until it clears.
    static func skipsForOff(_ settings: Settings, signals: KeepAwakeSignals) -> Set<KeepAwakeRule> {
        Set(settings.rulesEnabled ? KeepAwakeRules.holding(settings.rules, signals: signals, vetoed: false) : [])
    }
}

/// One wording for every surface (tile, Dashboard, sidebar, page, menus,
/// the assertion name in `pmset -g assertions`). Content style §4.
enum KeepAwakeText {
    static func tile(_ holder: KeepAwakeHolder?, skipping: KeepAwakeRule?, lastStop: KeepAwakeStop?, paused: Bool = false, now: Date,
                     agents: [String] = [], clock: (Date) -> String = clock) -> String {
        switch holder {
        case nil:
            // After a restart the reason is gone, the wait is not.
            if paused { return "Paused · " + (lastStop.map { stopWords($0) + " · " } ?? "") + "resumes on power" }
            if let lastStop { return "Stopped · " + stopWords(lastStop) }
            if let skipping { return "Off · skipping " + shortName(skipping) }
            return "Keep Awake is off"
        case .session(let session):
            switch session.end {
            case .whenTurnedOff: return "Until you turn it off"
            case .at(let end, let showsClock):
                return showsClock ? "Until " + clock(end)
                    : CaffeinateService.formatCompact(end.timeIntervalSince(now)) + " left"
            case .whenAppQuits(_, let name): return "While \(name) runs"
            }
        case .rule(.agentsWorking): return agentWords(agents)
        case .rule(let rule): return ruleWords(rule)
        }
    }

    /// "Claude Code is working", "Claude Code and Codex are working".
    static func agentWords(_ names: [String]) -> String {
        switch names.count {
        case 0: return "An AI agent is working"
        case 1: return "\(names[0]) is working"
        case 2: return "\(names[0]) and \(names[1]) are working"
        default: return "\(names.count) AI agents are working"
        }
    }

    /// "Claude Code needs you", "Claude Code and Codex need you"; nil when no one waits.
    static func waitingWords(_ names: [String]) -> String? {
        switch names.count {
        case 0: return nil
        case 1: return "\(names[0]) needs you"
        case 2: return "\(names[0]) and \(names[1]) need you"
        default: return "\(names.count) AI agents need you"
        }
    }

    static func sidebar(_ holder: KeepAwakeHolder?, now: Date, clock: (Date) -> String = clock) -> String {
        switch holder {
        case nil: return "Off"
        case .rule: return "On · auto"
        case .session(let session):
            switch session.end {
            case .whenTurnedOff: return "On"
            case .at(let end, let showsClock):
                return "On · " + (showsClock ? clock(end) : CaffeinateService.formatCompact(end.timeIntervalSince(now)))
            case .whenAppQuits(_, let name): return "On · " + name
            }
        }
    }

    static func assertionName(_ holder: KeepAwakeHolder?, clock: (Date) -> String = clock) -> String {
        let reason: String
        switch holder {
        case nil: return ""
        case .rule(let rule):
            switch rule {
            case .externalDisplay: reason = "external display"
            case .powerAdapter: reason = "on power adapter"
            case .agentsWorking: reason = "AI agent working"   // fixed: names changing mustn't re-create the assertion
            default: reason = ruleWords(rule)
            }
        case .session(let session):
            switch session.end {
            case .whenTurnedOff: reason = "until turned off"
            case .at(let end, let showsClock):
                reason = showsClock ? "until " + clock(end) : length(end.timeIntervalSince(session.startedAt))
            case .whenAppQuits(_, let name): reason = "while \(name) runs"
            }
        }
        // ASCII punctuation and spaces: `pmset -g assertions` prints a "·" or
        // the clock's narrow no-break space as "�".
        let plain = reason.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
        return String(("Loki Keep Awake: " + plain).prefix(128))
    }

    /// The ⌥K pill: "Keep Awake on · 1 hr", "Keep Awake off".
    static func feedback(_ holder: KeepAwakeHolder?, clock: (Date) -> String = clock) -> String {
        guard case .session(let session)? = holder else { return holder == nil ? "Keep Awake off" : "Keep Awake on" }
        switch session.end {
        case .whenTurnedOff: return "Keep Awake on"
        case .at(let end, let showsClock):
            return "Keep Awake on · " + (showsClock ? "until " + clock(end) : length(end.timeIntervalSince(session.startedAt)))
        case .whenAppQuits(_, let name): return "Keep Awake on · while \(name) runs"
        }
    }

    /// A length menu item: "Until you turn it off", "15 min", "1 hr".
    static func lengthTitle(_ seconds: TimeInterval?) -> String {
        seconds.map(length) ?? "Until you turn it off"
    }

    /// "Xcode is running", "External display"…
    static func ruleWords(_ rule: KeepAwakeRule) -> String {
        switch rule {
        case .appRunning(_, let name): return "\(name) is running"
        case .appInFront(_, let name): return "\(name) is in front"
        case .externalDisplay: return "External display"
        case .powerAdapter: return "On power adapter"
        case .agentsWorking: return agentWords([])
        }
    }

    /// The page's rule row: "When Xcode is running".
    static func ruleTitle(_ rule: KeepAwakeRule) -> String {
        switch rule {
        case .appRunning(_, let name): return "When \(name) is running"
        case .appInFront(_, let name): return "When \(name) is in front"
        case .externalDisplay: return "When an external display is connected"
        case .powerAdapter: return "When on the power adapter"
        case .agentsWorking: return "When an AI agent is working"
        }
    }

    static func shortName(_ rule: KeepAwakeRule) -> String {
        switch rule {
        case .appRunning(_, let name), .appInFront(_, let name): return name
        case .externalDisplay: return "external display"
        case .powerAdapter: return "power adapter"
        case .agentsWorking: return "AI agents"
        }
    }

    static func stopWords(_ stop: KeepAwakeStop) -> String {
        switch stop {
        case .battery(let percent): return "battery \(percent)%"
        case .lowPowerMode: return "Low Power Mode"
        case .thermal: return "Mac running hot"
        case .appQuit(let name): return "\(name) quit"
        }
    }

    /// "15 min", "1 hr", "1 hr 30 min" (content style §4 units).
    static func length(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded()))   // a 20 s session reads "1 min", not "0 min"
        let hours = minutes / 60, rest = minutes % 60
        switch (hours, rest) {
        case (0, _): return "\(rest) min"
        case (_, 0): return "\(hours) hr"
        default: return "\(hours) hr \(rest) min"
        }
    }

    static func clock(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }
}

/// `loki://keep-awake/on?minutes=30` and friends (for Shortcuts, scripts).
/// Only Keep Awake verbs exist: any web page can ask to open a loki:// link,
/// and keeping the Mac awake is all such a link can do.
enum KeepAwakeURL {
    enum Command: Equatable {
        /// nil = the default length.
        case on(KeepAwakeEnd?)
        case off
        case toggle
    }

    /// nil for anything malformed, unknown, zero or negative: a bad link
    /// changes nothing (it never stops a running session).
    static func parse(_ url: URL, now: Date, calendar: Calendar = .current) -> Command? {
        guard url.scheme?.lowercased() == "loki", url.host?.lowercased() == "keep-awake",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let items = components.queryItems ?? []
        switch url.path.lowercased() {
        case "/off": return items.isEmpty ? .off : nil
        case "/toggle": return items.isEmpty ? .toggle : nil
        case "/on": break
        default: return nil
        }
        guard items.count <= 1 else { return nil }
        guard let item = items.first else { return .on(nil) }
        guard let value = item.value, !value.isEmpty else { return nil }
        switch item.name {
        case "minutes", "hours":
            guard let number = Double(value), number > 0, number.isFinite, number <= 24 * 60 * 7 else { return nil }
            let seconds = number * (item.name == "hours" ? 3600 : 60)
            guard seconds <= 7 * 86_400 else { return nil }
            return .on(.at(now.addingTimeInterval(seconds), showsClock: false))
        case "until":
            let parts = value.split(separator: ":").map { Int($0) }
            guard parts.count == 2, let hour = parts[0], let minute = parts[1],
                  let date = KeepAwakePolicy.untilDate(hour: hour, minute: minute, now: now, calendar: calendar) else { return nil }
            return .on(.at(date, showsClock: true))
        case "app":
            guard value.range(of: #"^[A-Za-z0-9.\-]+$"#, options: .regularExpression) != nil else { return nil }
            return .on(.whenAppQuits(bundleID: value, name: value))
        default:
            return nil
        }
    }
}
