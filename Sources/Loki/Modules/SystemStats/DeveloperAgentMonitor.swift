import AppKit
import Darwin
import Foundation

public enum AgentActivityState: String, Sendable, CaseIterable, Hashable {
    case working, needsInput, idle

    public nonisolated var title: String {
        switch self {
        case .working: return "Working"
        case .needsInput: return "Needs input"
        case .idle: return "Idle"
        }
    }
}

public struct AgentSessionInfo: Identifiable, Sendable, Hashable {
    public nonisolated var id: Int32 { pid }
    public let pid: Int32
    public let agentName: String
    public let state: AgentActivityState
    public let projectDirectory: URL?
    public let sessionDetail: String?
    public let cpuPercent: Double
    public let physFootprintBytes: UInt64
    public let uptimeSeconds: TimeInterval
    public let childProcessCount: Int
    public let childPIDs: [Int32]
    public let listeningPorts: [UInt16]

    public nonisolated init(
        pid: Int32, agentName: String, state: AgentActivityState,
        projectDirectory: URL?, sessionDetail: String?, cpuPercent: Double,
        physFootprintBytes: UInt64, uptimeSeconds: TimeInterval,
        childProcessCount: Int, childPIDs: [Int32], listeningPorts: [UInt16]
    ) {
        self.pid = pid
        self.agentName = agentName
        self.state = state
        self.projectDirectory = projectDirectory
        self.sessionDetail = sessionDetail
        self.cpuPercent = cpuPercent
        self.physFootprintBytes = physFootprintBytes
        self.uptimeSeconds = uptimeSeconds
        self.childProcessCount = childProcessCount
        self.childPIDs = childPIDs
        self.listeningPorts = listeningPorts
    }
}

/// Native, best-effort sampling. Processes without an activity signal are idle.
/// A session is omitted if its nonoptional resource totals cannot be measured.
public final class DeveloperAgentMonitor: @unchecked Sendable {
    private nonisolated let lock = NSLock()
    // The lock serializes whole scans so overlapping callers cannot reverse baselines.
    private nonisolated(unsafe) var cpuBaselines: [Int32: (
        seconds: UInt64, microseconds: UInt64, nanoseconds: UInt64, sampledAt: TimeInterval
    )] = [:]

    public nonisolated init() {}

    public nonisolated func scanAgentSessions(
        listeningPorts: [ListeningPortInfo] = [], excludedPIDs: Set<Int32> = []
    ) -> [AgentSessionInfo] {
        lock.lock()
        defer { lock.unlock() }

        let processes = Self.processSnapshot()
        let now = Date()
        let sampledAt = ProcessInfo.processInfo.systemUptime
        var children: [Int32: [Int32]] = [:]
        for (pid, info) in processes {
            if let parent = Int32(exactly: info.pbsd.pbi_ppid) {
                children[parent, default: []].append(pid)
            }
        }
        let protectedRoots = excludedPIDs.union([getpid()])
        var protectedPIDs = protectedRoots
        for root in protectedRoots {
            protectedPIDs.formUnion(Self.descendants(of: root, children: children))
        }

        var sessions: [Int32: (name: String, state: AgentActivityState, cwd: URL?, detail: String?)] = [:]
        let home = FileManager.default.homeDirectoryForCurrentUser
        let claudeDirectory = home.appendingPathComponent(".claude/sessions", isDirectory: true)
        let claudeFiles = (try? FileManager.default.contentsOfDirectory(
            at: claudeDirectory, includingPropertiesForKeys: nil
        )) ?? []
        for file in claudeFiles.sorted(by: { $0.path < $1.path }) where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let pid = object["pid"] as? Int32,
                  let info = processes[pid], !protectedPIDs.contains(pid),
                  let session = Self.parseClaudeSessionData(data, liveStart: Self.startDate(info.pbsd))
            else { continue }
            sessions[pid] = ("Claude Code", session.state,
                             Self.directoryURL(session.cwd) ?? Self.workingDirectory(pid: pid), session.detail)
        }

        var candidates: [Int32: (name: String, args: [String], isCodexApp: Bool)] = [:]
        for (pid, info) in processes where !protectedPIDs.contains(pid) && sessions[pid] == nil {
            let path = Self.executablePath(pid: pid)
            let name = Self.fixedString(info.pbsd.pbi_name) ?? Self.fixedString(info.pbsd.pbi_comm) ?? ""
            let executable = Self.basename(path ?? name)
            let application = NSRunningApplication(processIdentifier: pid)
            // Only interpreters need argv to classify their script. Never inspect envp.
            let args = Self.isInterpreter(executable) || executable == "codex"
                ? Self.commandArguments(pid: pid) : []
            guard let agent = Self.classifyAgentProcess(
                processName: name, executablePath: path, commandArgs: args,
                bundleIdentifier: application?.bundleIdentifier
            ), agent != "Claude Code" else { continue }
            candidates[pid] = (agent, args, application?.bundleIdentifier == "com.openai.codex"
                               || path?.contains("/Codex.app/") == true)
        }

        let codexRoots = Set(candidates.filter { $0.value.name == "Codex" }.keys)
        let rollouts = codexRoots.isEmpty ? [] : Self.recentCodexRollouts(home: home, now: now)
        var usedRollouts: Set<URL> = []
        for pid in codexRoots.sorted() {
            guard let candidate = candidates[pid], let info = processes[pid],
                  !Self.hasAncestor(pid, in: codexRoots.union(Set(sessions.keys)), processes: processes)
            else { continue }
            var cwd = Self.workingDirectory(pid: pid)
            if cwd?.path == "/", let argumentDirectory = Self.codexArgumentDirectory(candidate.args) {
                cwd = argumentDirectory
            }
            // CWD is a best-effort association: rollouts do not record a process ID.
            // Prefer a matching originator and never assign one rollout to two roots.
            let matches = rollouts.filter {
                cwd != nil && $0.cwd == cwd && !usedRollouts.contains($0.url)
                    && $0.modified >= Self.startDate(info.pbsd).addingTimeInterval(-2)
            }.sorted {
                let lhs = Self.originatorMatches($0.originator, isApp: candidate.isCodexApp)
                let rhs = Self.originatorMatches($1.originator, isApp: candidate.isCodexApp)
                if lhs != rhs { return lhs }
                if $0.modified != $1.modified { return $0.modified > $1.modified }
                return $0.url.path < $1.url.path
            }
            var state: AgentActivityState = .idle
            var detail: String?
            if let rollout = matches.first {
                usedRollouts.insert(rollout.url)
                detail = rollout.sessionID
                if let tail = AgentScan.tailWithTurnMarker(of: rollout.url) {
                    state = Self.classifyCodexRolloutTail(tail)
                }
            }
            sessions[pid] = ("Codex", state, cwd, detail)
        }
        let sessionRoots = Set(sessions.keys)
        var claimedPIDs = sessionRoots
        for root in sessionRoots { claimedPIDs.formUnion(Self.descendants(of: root, children: children)) }
        for (pid, candidate) in candidates where candidate.name != "Codex" {
            // A generic app tree must not hide a Claude/Codex session's activity
            // or count resources already attributed to that session.
            guard !claimedPIDs.contains(pid),
                  sessionRoots.isDisjoint(with: Self.descendants(of: pid, children: children)) else { continue }
            sessions[pid] = (candidate.name, .idle, Self.workingDirectory(pid: pid), nil)
        }

        // Keep the outermost matched root, including Cursor's helper tree.
        // This prevents nested agents from counting the same resources twice.
        let roots = Set(sessions.keys)
        var results: [AgentSessionInfo] = []
        var measuredPIDs: Set<Int32> = []
        for pid in roots.sorted() {
            guard !Self.hasAncestor(pid, in: roots, processes: processes),
                  let session = sessions[pid], let info = processes[pid] else { continue }
            let childPIDs = Self.descendants(of: pid, children: children)
            let members = [pid] + childPIDs
            // A parent of a protected process cannot expose that process through a row.
            guard protectedPIDs.isDisjoint(with: members) else { continue }
            var footprint: UInt64 = 0
            var cpu = 0.0
            var complete = true
            for member in members {
                guard let sample = processes[member],
                      let bytes = Self.physicalFootprint(pid: member, expected: sample.pbsd)
                else { complete = false; break }
                let memorySum = footprint.addingReportingOverflow(bytes)
                let ticks = sample.ptinfo.pti_total_user.addingReportingOverflow(sample.ptinfo.pti_total_system)
                guard !memorySum.overflow, !ticks.overflow else { complete = false; break }
                footprint = memorySum.partialValue
                if let previous = cpuBaselines[member],
                   previous.seconds == sample.pbsd.pbi_start_tvsec,
                   previous.microseconds == sample.pbsd.pbi_start_tvusec,
                   sampledAt > previous.sampledAt, ticks.partialValue >= previous.nanoseconds {
                    cpu += Double(ticks.partialValue - previous.nanoseconds)
                        / (sampledAt - previous.sampledAt) / 1_000_000_000 * 100
                }
                cpuBaselines[member] = (sample.pbsd.pbi_start_tvsec, sample.pbsd.pbi_start_tvusec,
                                        ticks.partialValue, sampledAt)
                measuredPIDs.insert(member)
            }
            let uptime = now.timeIntervalSince(Self.startDate(info.pbsd))
            guard complete, uptime >= 0 else { continue }
            results.append(AgentSessionInfo(
                pid: pid, agentName: session.name, state: session.state,
                projectDirectory: session.cwd, sessionDetail: session.detail, cpuPercent: cpu,
                physFootprintBytes: footprint, uptimeSeconds: uptime,
                childProcessCount: childPIDs.count, childPIDs: childPIDs,
                listeningPorts: Self.matchListeningPorts(listeningPorts, rootPID: pid, childPIDs: childPIDs)
            ))
        }
        cpuBaselines = cpuBaselines.filter { measuredPIDs.contains($0.key) }
        return results.sorted {
            let lhs = Self.stateRank($0.state), rhs = Self.stateRank($1.state)
            if lhs != rhs { return lhs < rhs }
            if $0.physFootprintBytes != $1.physFootprintBytes { return $0.physFootprintBytes > $1.physFootprintBytes }
            return $0.pid < $1.pid
        }
    }

    public nonisolated static func parseClaudeSessionData(
        _ data: Data, liveStart: Date?
    ) -> (pid: Int32, state: AgentActivityState, cwd: String?, detail: String?)? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pid = object["pid"] as? Int32, pid > 1, let liveStart else { return nil }
        let domain = object["pidDomain"] as? String
        guard domain == nil || domain == "darwin" else { return nil }
        let procStart = object["procStart"] as? String
        if object["procStart"] != nil {
            guard let procStart, let recorded = KeepAwakeAgents.parseProcStart(procStart),
                  abs(recorded.timeIntervalSince(liveStart)) <= 2 else { return nil }
        }
        let status = object["status"] as? String
        let state: AgentActivityState
        if KeepAwakeAgents.claudeWaiting(status: status, pidDomain: domain, procStart: procStart, liveStart: liveStart) {
            state = .needsInput
        } else if KeepAwakeAgents.claudeWorking(status: status, pidDomain: domain, procStart: procStart, liveStart: liveStart) {
            state = .working
        } else {
            state = .idle
        }
        return (pid, state, nonempty(object["cwd"] as? String),
                nonempty(object["title"] as? String) ?? nonempty(object["name"] as? String)
                    ?? nonempty(object["sessionId"] as? String))
    }

    public nonisolated static func parseCodexSessionMeta(
        _ firstLineData: Data
    ) -> (cwd: String?, originator: String?, sessionId: String?) {
        let line = firstLineData.prefix { $0 != 10 }
        guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
              object["type"] as? String == "session_meta",
              let payload = object["payload"] as? [String: Any] else { return (nil, nil, nil) }
        return (nonempty(payload["cwd"] as? String), nonempty(payload["originator"] as? String),
                nonempty(payload["id"] as? String) ?? nonempty(payload["sessionId"] as? String))
    }

    public nonisolated static func classifyCodexRolloutTail(_ tail: String) -> AgentActivityState {
        if KeepAwakeAgents.codexWaiting(tail: tail) { return .needsInput }
        return KeepAwakeAgents.codexTurnOpen(tail: tail) ? .working : .idle
    }

    public nonisolated static func classifyAgentProcess(
        processName: String, executablePath: String?, commandArgs: [String], bundleIdentifier: String?
    ) -> String? {
        let executable = basename(nonempty(executablePath) ?? processName)
        guard executable != "gemma-writer", !executable.contains("antigravity"),
              bundleIdentifier?.lowercased().contains("antigravity") != true else { return nil }
        if bundleIdentifier == "com.todesktop.230313mzl4w4u92" { return "Cursor" }
        switch executable {
        case "claude": return "Claude Code"
        case "codex": return "Codex"
        case "cursor", "cursor-agent": return "Cursor"
        case "aider": return "Aider"
        case "gemini": return "Gemini CLI"
        case "opencode": return "OpenCode"
        default: break
        }
        guard isInterpreter(executable), let target = invocationTarget(commandArgs),
              !target.lowercased().contains("antigravity"),
              !target.lowercased().contains("gemma-writer") else { return nil }
        let script = basename(target)
        let components = target.lowercased().split(separator: "/")
        if executable.hasPrefix("python") {
            if target == "aider" || target.hasPrefix("aider.")
                || ["aider", "aider.py"].contains(script)
                || (components.contains("aider") && script == "__main__.py") { return "Aider" }
        } else {
            if ["gemini", "gemini.js", "gemini-cli", "gemini-cli.js"].contains(script)
                || components.contains("gemini-cli") { return "Gemini CLI" }
            if ["opencode", "opencode.js", "opencode-cli.js"].contains(script)
                || components.contains("opencode") || components.contains("opencode-ai") { return "OpenCode" }
        }
        return nil
    }

    public nonisolated static func matchListeningPorts(
        _ ports: [ListeningPortInfo], rootPID: Int32, childPIDs: [Int32]
    ) -> [UInt16] {
        let owners = Set(childPIDs).union([rootPID])
        return Set(ports.filter { owners.contains($0.pid) }.map(\.port)).sorted()
    }

    public nonisolated static func isSafeToTerminate(
        pid: Int32, excludedPIDs: Set<Int32> = [], selfPID: Int32 = getpid()
    ) -> Bool {
        safeTerminationInfo(pid: pid, excludedPIDs: excludedPIDs, selfPID: selfPID) != nil
    }

    /// True means a request was accepted; exit may happen later.
    @discardableResult
    public nonisolated static func terminatePID(
        _ pid: Int32, force: Bool = false, excludedPIDs: Set<Int32> = []
    ) -> Bool {
        guard let checked = safeTerminationInfo(pid: pid, excludedPIDs: excludedPIDs, selfPID: getpid())
        else { return false }
        if let application = NSRunningApplication(processIdentifier: pid),
           force ? application.forceTerminate() : application.terminate() { return true }
        // Recheck identity and ancestry immediately before addressing a PID with a signal.
        guard let latest = safeTerminationInfo(pid: pid, excludedPIDs: excludedPIDs, selfPID: getpid()),
              sameProcess(checked, latest), checked.pbi_ppid == latest.pbi_ppid else { return false }
        return Darwin.kill(pid, force ? SIGKILL : SIGTERM) == 0
    }

    private nonisolated static func safeTerminationInfo(
        pid: Int32, excludedPIDs: Set<Int32>, selfPID: Int32
    ) -> proc_bsdinfo? {
        guard pid > 1, let info = bsdInfo(pid: pid), info.pbi_uid == getuid() else { return nil }
        let protected = excludedPIDs.union([selfPID, getpid()])
        var ancestor = pid
        var visited: Set<Int32> = []
        while ancestor > 1 {
            guard !protected.contains(ancestor), visited.insert(ancestor).inserted,
                  let parent = bsdInfo(pid: ancestor), let next = Int32(exactly: parent.pbi_ppid)
            else { return nil }
            ancestor = next
        }
        return info
    }

    private nonisolated static func processSnapshot() -> [Int32: proc_taskallinfo] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [:] }
        var pids = [Int32](repeating: 0, count: Int(count) + 256)
        let filled = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        // Fail closed rather than relying on an incomplete tree for protection.
        guard filled > 0, Int(filled) < pids.count else { return [:] }
        var snapshot: [Int32: proc_taskallinfo] = [:]
        let uid = getuid()
        for pid in pids.prefix(Int(filled)) where pid > 1 {
            var info = proc_taskallinfo()
            let size = Int32(MemoryLayout<proc_taskallinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &info, size) == size,
                  info.pbsd.pbi_pid == UInt32(pid), info.pbsd.pbi_uid == uid,
                  info.pbsd.pbi_start_tvsec > 0, info.pbsd.pbi_start_tvusec < 1_000_000 else { continue }
            snapshot[pid] = info
        }
        return snapshot
    }

    private nonisolated static func descendants(of root: Int32, children: [Int32: [Int32]]) -> [Int32] {
        var visited: Set<Int32> = [root]
        var queue = [root]
        var index = 0
        while index < queue.count {
            let parent = queue[index]
            index += 1
            for child in children[parent] ?? [] where visited.insert(child).inserted { queue.append(child) }
        }
        return queue.dropFirst().sorted()
    }

    private nonisolated static func hasAncestor(
        _ pid: Int32, in roots: Set<Int32>, processes: [Int32: proc_taskallinfo]
    ) -> Bool {
        var current = pid
        var visited: Set<Int32> = [pid]
        while let info = processes[current], let parent = Int32(exactly: info.pbsd.pbi_ppid), parent > 1 {
            if roots.contains(parent) { return true }
            guard visited.insert(parent).inserted else { return true }
            current = parent
        }
        return false
    }

    private nonisolated static func recentCodexRollouts(home: URL, now: Date) -> [(
        url: URL, cwd: URL?, originator: String?, sessionID: String?, modified: Date
    )] {
        let root = home.appendingPathComponent(".codex/sessions", isDirectory: true)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var rollouts: [(url: URL, cwd: URL?, originator: String?, sessionID: String?, modified: Date)] = []
        for daysBack in 0..<3 {
            guard let day = calendar.date(byAdding: .day, value: -daysBack, to: now) else { continue }
            let parts = calendar.dateComponents([.year, .month, .day], from: day)
            guard let year = parts.year, let month = parts.month, let date = parts.day else { continue }
            let directory = root.appendingPathComponent(String(format: "%04d/%02d/%02d", year, month, date))
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.contentModificationDateKey]
            ) else { continue }
            for file in files where file.lastPathComponent.hasPrefix("rollout-") && file.pathExtension == "jsonl" {
                guard let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      modified >= now.addingTimeInterval(-4 * 3600),
                      let handle = try? FileHandle(forReadingFrom: file) else { continue }
                let data = try? handle.read(upToCount: 8192)
                try? handle.close()
                guard let data else { continue }
                let meta = parseCodexSessionMeta(data)
                guard let cwd = directoryURL(meta.cwd) else { continue }
                rollouts.append((file, cwd, meta.originator, meta.sessionId, modified))
            }
        }
        return rollouts
    }

    private nonisolated static func originatorMatches(_ originator: String?, isApp: Bool) -> Bool {
        guard let originator = originator?.lowercased() else { return false }
        return isApp ? originator.contains("desktop") || originator.contains("app") : originator.contains("cli")
    }

    private nonisolated static func codexArgumentDirectory(_ args: [String]) -> URL? {
        for (index, arg) in args.enumerated().dropFirst() {
            if (arg == "-C" || arg == "--cd"), index + 1 < args.count {
                if let directory = directoryURL(args[index + 1]) { return directory }
            } else if arg.hasPrefix("--cd=") {
                if let directory = directoryURL(String(arg.dropFirst(5))) { return directory }
            } else if arg.hasPrefix("-C"), arg.count > 2 {
                if let directory = directoryURL(String(arg.dropFirst(2))) { return directory }
            }
        }
        return nil
    }

    private nonisolated static func invocationTarget(_ args: [String]) -> String? {
        var index = 1
        while index < args.count {
            let arg = args[index]
            if ["-c", "-e", "--eval", "-p", "--print"].contains(arg) { return nil }
            if arg == "-m" { return index + 1 < args.count ? args[index + 1] : nil }
            if arg == "--" { return index + 1 < args.count ? args[index + 1] : nil }
            if ["-W", "-X", "--require", "-r", "--import", "--loader", "--experimental-loader"].contains(arg) {
                index += 2
            } else if arg.hasPrefix("-") || arg == "run" {
                index += 1
            } else {
                return arg
            }
        }
        return nil
    }

    private nonisolated static func isInterpreter(_ name: String) -> Bool {
        if ["node", "nodejs", "bun"].contains(name) { return true }
        guard name.hasPrefix("python") else { return false }
        return name.dropFirst(6).allSatisfy { $0.isNumber || $0 == "." }
    }

    private nonisolated static func bsdInfo(pid: Int32) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 1, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_pid == UInt32(pid) else { return nil }
        return info
    }

    private nonisolated static func sameProcess(_ lhs: proc_bsdinfo, _ rhs: proc_bsdinfo) -> Bool {
        lhs.pbi_pid == rhs.pbi_pid && lhs.pbi_uid == rhs.pbi_uid
            && lhs.pbi_start_tvsec == rhs.pbi_start_tvsec && lhs.pbi_start_tvusec == rhs.pbi_start_tvusec
    }

    private nonisolated static func physicalFootprint(pid: Int32, expected: proc_bsdinfo) -> UInt64? {
        guard let before = bsdInfo(pid: pid), sameProcess(before, expected) else { return nil }
        var usage = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard status == 0, let after = bsdInfo(pid: pid), sameProcess(after, expected) else { return nil }
        return usage.ri_phys_footprint
    }

    private nonisolated static func executablePath(pid: Int32) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = buffer.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
        guard length > 0 else { return nil }
        return nonempty(String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self))
    }

    private nonisolated static func workingDirectory(pid: Int32) -> URL? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return directoryURL(fixedString(info.pvi_cdir.vip_path))
    }

    private nonisolated static func commandArguments(pid: Int32) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_ARGMAX]
        var argMax: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctl(&mib, 2, &argMax, &size, nil, 0) == 0,
              argMax > 0, argMax <= 16 * 1024 * 1024 else { return [] }
        var buffer = [UInt8](repeating: 0, count: Int(argMax))
        size = buffer.count
        mib = [CTL_KERN, KERN_PROCARGS2, pid]
        let result = buffer.withUnsafeMutableBytes { sysctl(&mib, 3, $0.baseAddress, &size, nil, 0) }
        guard result == 0, size > MemoryLayout<Int32>.size, size <= buffer.count else { return [] }
        let argc = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard argc > 0, Int(argc) <= size - MemoryLayout<Int32>.size else { return [] }
        var cursor = MemoryLayout<Int32>.size
        while cursor < size, buffer[cursor] != 0 { cursor += 1 }
        while cursor < size, buffer[cursor] == 0 { cursor += 1 }
        var args: [String] = []
        // KERN_PROCARGS2 includes the environment after argv. Stop at argc.
        for _ in 0..<Int(argc) {
            let start = cursor
            while cursor < size, buffer[cursor] != 0 { cursor += 1 }
            guard cursor < size else { return [] }
            args.append(String(decoding: buffer[start..<cursor], as: UTF8.self))
            cursor += 1
        }
        return args
    }

    private nonisolated static func startDate(_ info: proc_bsdinfo) -> Date {
        Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000)
    }

    private nonisolated static func directoryURL(_ path: String?) -> URL? {
        guard let path = nonempty(path), path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    }

    private nonisolated static func basename(_ path: String) -> String {
        (path as NSString).lastPathComponent.lowercased()
    }

    private nonisolated static func nonempty(_ text: String?) -> String? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    private nonisolated static func fixedString<T>(_ value: T) -> String? {
        withUnsafeBytes(of: value) { bytes in
            guard let end = bytes.firstIndex(of: 0), end > 0 else { return nil }
            return String(bytes: bytes[..<end], encoding: .utf8)
        }
    }

    private nonisolated static func stateRank(_ state: AgentActivityState) -> Int {
        switch state {
        case .needsInput: return 0
        case .working: return 1
        case .idle: return 2
        }
    }
}
