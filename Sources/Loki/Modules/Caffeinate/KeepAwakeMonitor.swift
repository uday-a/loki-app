import AppKit
import CoreGraphics
import Darwin
import IOKit.ps
import notify

/// Watches what Keep Awake's rules and safety stops depend on and reports
/// each change. Runs only while something needs it (a session, or rules):
/// otherwise nothing is registered. All events (research §4.3), except one
/// poll: AI agents' turn state, every 10 s, only while that rule is on.
@MainActor
final class KeepAwakeMonitor {
    private(set) var signals = KeepAwakeSignals()
    var onChange: (KeepAwakeSignals) -> Void = { _ in }
    private(set) var isRunning = false

    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var powerToken: Int32 = NOTIFY_TOKEN_INVALID
    private var displayDebounce: DispatchWorkItem?
    private var agentTimer: Timer?
    private var agentScanTask: Task<Void, Never>?
    private var agentScanGeneration: UInt = 0
    private var agentLastSeen: [String: Date] = [:]

    /// Polls the agents' turn state while true (the AI-agent rule is on).
    var watchesAgents = false {
        didSet {
            guard watchesAgents != oldValue else { return }
            agentTimer?.invalidate()
            agentTimer = nil
            invalidateAgentScan()
            agentLastSeen = [:]
            signals.workingAgents = []
            signals.waitingAgents = []
            guard watchesAgents else { return }
            let timer = Timer(timeInterval: KeepAwakeAgents.pollInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.pollAgents() }
            }
            timer.tolerance = 2
            RunLoop.main.add(timer, forMode: .common)
            agentTimer = timer
            // First read on the next turn, not inside the apply() that turned it on.
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.pollAgents() } }
        }
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.didLaunchApplicationNotification) { $0.readApps() }
        observe(workspace, NSWorkspace.didTerminateApplicationNotification) { $0.readApps() }
        observe(workspace, NSWorkspace.didActivateApplicationNotification) { $0.readApps() }
        // Run-loop timers stop while the Mac sleeps: re-read everything on wake.
        observe(workspace, NSWorkspace.didWakeNotification) { $0.readAll() }
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification) { $0.signals.userSessionActive = false }
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { $0.signals.userSessionActive = true }
        // Undocumented but long-standing (Caffeine, Jiggler); Lock Screen from
        // the Apple menu doesn't send the session notifications.
        let distributed = DistributedNotificationCenter.default()
        observe(distributed, Notification.Name("com.apple.screenIsLocked")) { $0.signals.screenLocked = true }
        observe(distributed, Notification.Name("com.apple.screenIsUnlocked")) { $0.signals.screenLocked = false }
        // Screen changes come in bursts (resolution, arrangement, Sidecar).
        observe(NotificationCenter.default, NSApplication.didChangeScreenParametersNotification) { monitor in
            monitor.displayDebounce?.cancel()
            let work = DispatchWorkItem { [weak monitor] in
                MainActor.assumeIsolated {
                    monitor?.readDisplays()
                    if let monitor { monitor.onChange(monitor.signals) }
                }
            }
            monitor.displayDebounce = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
        }
        // Posted on a global queue; observe() hops to the main actor.
        observe(NotificationCenter.default, .NSProcessInfoPowerStateDidChange) {
            $0.signals.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        observe(NotificationCenter.default, ProcessInfo.thermalStateDidChangeNotification) {
            let thermal = ProcessInfo.processInfo.thermalState
            $0.signals.thermalSerious = (thermal == .serious || thermal == .critical)
        }
        // Battery percent and power source changes.
        notify_register_dispatch("com.apple.system.powersources", &powerToken, .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.readPower()
                self.onChange(self.signals)
            }
        }
        readAll()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
        if powerToken != NOTIFY_TOKEN_INVALID { notify_cancel(powerToken) }
        powerToken = NOTIFY_TOKEN_INVALID
        displayDebounce?.cancel()
        invalidateAgentScan()
        watchesAgents = false
    }

    /// Agents working now, kept for the grace after they were last seen;
    /// reports only when the list changes (no apply() every 10 s).
    /// Waiting agents have no grace: the badge clears as soon as you answer.
    func pollAgents(now: Date = Date()) {
        guard watchesAgents else { return }
        scheduleAgentScan(now: now)
    }

    /// One read for a surface that just opened. The monitor and its surfaces
    /// share a single scan, so a timer tick cannot start duplicate file work.
    func peekWaitingAgentsInBackground(now: Date = Date()) async {
        await scheduleAgentScan(now: now).value
    }

    @discardableResult
    private func scheduleAgentScan(now: Date) -> Task<Void, Never> {
        if let agentScanTask { return agentScanTask }
        let generation = agentScanGeneration
        let task = Task { [weak self] in
            let scan = await Task.detached(priority: .utility) {
                AgentScan.scan(now: now)
            }.value
            guard let self, !Task.isCancelled, generation == self.agentScanGeneration else { return }
            self.agentScanTask = nil
            if self.watchesAgents {
                self.applyAgentScan(scan, now: now)
            } else {
                self.applyWaitingAgents(scan.waiting)
            }
        }
        agentScanTask = task
        return task
    }

    private func invalidateAgentScan() {
        agentScanGeneration &+= 1
        agentScanTask?.cancel()
        agentScanTask = nil
    }

    private func applyWaitingAgents(_ waiting: [String]) {
        guard waiting != signals.waitingAgents else { return }
        signals.waitingAgents = waiting
        onChange(signals)
    }

    private func applyAgentScan(_ scan: AgentScan.Result, now: Date) {
        for name in scan.working { agentLastSeen[name] = now }
        // Clear grace when an agent is waiting (and no other session of it is working)
        // so Keep Awake doesn't stay held while it's stalled on your prompt.
        for name in scan.waiting where !scan.working.contains(name) { agentLastSeen[name] = nil }
        let list = KeepAwakeAgents.working(lastSeen: agentLastSeen, now: now)
        agentLastSeen = agentLastSeen.filter { list.contains($0.key) }
        guard list != signals.workingAgents || scan.waiting != signals.waitingAgents else { return }
        signals.workingAgents = list
        signals.waitingAgents = scan.waiting
        onChange(signals)
    }

    /// Fresh signals now (a session starting needs the battery and power state).
    func refresh() -> KeepAwakeSignals {
        readApps()
        readDisplays()
        readPower()
        signals.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        let thermal = ProcessInfo.processInfo.thermalState
        signals.thermalSerious = (thermal == .serious || thermal == .critical)
        // The session notifications are missed while stopped, so read the
        // state too: a stale "switched out" would hold nothing while saying on.
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        signals.screenLocked = session?["CGSSessionScreenIsLocked"] as? Bool ?? false
        signals.userSessionActive = session?[kCGSessionOnConsoleKey as String] as? Bool ?? true
        return signals
    }

    private func readAll() {
        _ = refresh()
        pollAgents()
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ update: @escaping @MainActor (KeepAwakeMonitor) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                update(self)
                self.onChange(self.signals)
            }
        }
        observers.append((center, token))
    }

    private func readApps() {
        signals.runningBundleIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        signals.frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    }

    /// `CGGetOnlineDisplayList` includes mirrored displays; only the returned
    /// count is read. Sidecar and AirPlay count as external.
    private func readDisplays() {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count) == .success else { return }
        signals.externalDisplays = KeepAwakeSignals.externalDisplayCount(ids.prefix(Int(count)).map { CGDisplayIsBuiltin($0) != 0 })
    }

    private func readPower() {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return }
        let list = (IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]) ?? []
        let descriptions = list.compactMap { IOPSGetPowerSourceDescription(blob, $0)?.takeUnretainedValue() as? [String: Any] }
        let providing = IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() as String?
        let reading = KeepAwakeSignals.battery(descriptions: descriptions, providing: providing)
        signals.batteryPercent = reading.percent
        signals.onPowerAdapter = reading.onPowerAdapter
    }
}

/// Reads the agents' own turn state from disk and the process table. Codex
/// rollouts are bounded, but a busy session can still require several MB.
enum AgentScan {
    struct Result: Equatable, Sendable {
        var working: [String] = []
        var waiting: [String] = []
    }

    /// Working and waiting agents by name, from one read of each agent's files.
    static func scan(now: Date) -> Result {
        var result = Result()
        let claude = claudeState()
        if claude.working { result.working.append(KeepAwakeAgents.claude) }
        if claude.waiting { result.waiting.append(KeepAwakeAgents.claude) }
        let codex = codexState(now: now)
        if codex.working { result.working.append(KeepAwakeAgents.codex) }
        if codex.waiting { result.waiting.append(KeepAwakeAgents.codex) }
        return result
    }

    private struct ClaudeSession: Decodable {
        let pid: Int32
        let status: String?
        let pidDomain: String?
        let procStart: String?
    }

    /// `~/.claude/sessions/<pid>.json`, written by the Claude Code CLI and by
    /// Claude.app's Code sessions (the `.key` files next to them are skipped).
    /// Any session waiting on you wins over another one working.
    private static func claudeState() -> (working: Bool, waiting: Bool) {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/sessions", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return (false, false) }
        var state = (working: false, waiting: false)
        for url in files where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  let session = try? JSONDecoder().decode(ClaudeSession.self, from: data) else { continue }
            let live = startTime(of: session.pid)
            if KeepAwakeAgents.claudeWaiting(status: session.status, pidDomain: session.pidDomain,
                                             procStart: session.procStart, liveStart: live) {
                state.waiting = true
            } else if KeepAwakeAgents.claudeWorking(status: session.status, pidDomain: session.pidDomain,
                                                  procStart: session.procStart, liveStart: live) {
                state.working = true
            }
        }
        return state
    }

    /// Codex writes no status file: while a `codex` process runs, read the
    /// end of its recent rollouts (`~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl`).
    private static func codexState(now: Date) -> (working: Bool, waiting: Bool) {
        guard isRunning(named: "codex") else { return (false, false) }
        var state = (working: false, waiting: false)
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions", isDirectory: true)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        for daysBack in 0..<7 {
            guard let day = calendar.date(byAdding: .day, value: -daysBack, to: now) else { continue }
            let parts = calendar.dateComponents([.year, .month, .day], from: day)
            let dir = root.appendingPathComponent(String(format: "%04d/%02d/%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0))
            guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])
            else { continue }
            for url in files where url.lastPathComponent.hasPrefix("rollout-") && url.pathExtension == "jsonl" {
                guard let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      now.timeIntervalSince(modified) < 3600, let tail = tailWithTurnMarker(of: url) else { continue }
                if KeepAwakeAgents.codexWaiting(tail: tail) { state.waiting = true }
                else if KeepAwakeAgents.codexTurnOpen(tail: tail)
                    || KeepAwakeAgents.codexLongTurnOpen(tail: tail, scanned: codexScanBytes, sinceWrite: now.timeIntervalSince(modified)) { state.working = true }
            }
        }
        return state
    }

    static let codexScanBytes = 8 * 1024 * 1024

    /// Reads backwards from the end of `url` in chunks until a turn-boundary
    /// marker (`task_started`, `task_complete`, `turn_aborted`) is included or
    /// `maxBytes` is reached, so a turn that writes >64 KB of tool output is
    /// still recognized as open.
    internal static func tailWithTurnMarker(
        of url: URL,
        chunkSize: UInt64 = 64 * 1024,
        maxBytes: UInt64 = UInt64(codexScanBytes)
    ) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size > 0 else { return nil }
        var window = min(size, chunkSize)
        while true {
            try? handle.seek(toOffset: size - window)
            guard let data = try? handle.readToEnd() else { return nil }
            let text = String(decoding: data, as: UTF8.self)
            if text.contains(#""type":"task_started""#)
                || text.contains(#""type":"task_complete""#)
                || text.contains(#""type":"turn_aborted""#)
                || window >= size
                || window >= maxBytes {
                return text
            }
            window = min(size, min(maxBytes, window * 2))
        }
    }

    /// When a live process started, or nil if it's gone.
    private static func startTime(of pid: Int32) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000)
    }

    private static func isRunning(named name: String) -> Bool {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return false }
        var pids = [pid_t](repeating: 0, count: Int(count) + 32)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        var buffer = [CChar](repeating: 0, count: 256)
        for pid in pids.prefix(Int(max(0, filled))) where pid > 0 {
            if proc_name(pid, &buffer, UInt32(buffer.count)) > 0 {
                let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
                if String(decoding: bytes, as: UTF8.self) == name { return true }
            }
        }
        return false
    }
}
