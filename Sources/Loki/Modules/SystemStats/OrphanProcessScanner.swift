import Darwin
import Foundation

public struct DevProcessInfo: Identifiable, Sendable, Hashable {
    public nonisolated var id: Int32 { pid }
    public let pid: Int32
    public let parentPID: Int32
    public let name: String
    public let runtime: String
    public let commandHint: String
    public let cpuPercent: Double
    public let physFootprintBytes: UInt64
    public let uptimeSeconds: TimeInterval
    public let workingDirectory: URL?
    public let isOrphaned: Bool
    /// Lifetime captured with the sampled row, so a later action cannot hit a recycled PID.
    public let processIdentity: ListenerProcessIdentity?

    public nonisolated init(
        pid: Int32,
        parentPID: Int32,
        name: String,
        runtime: String,
        commandHint: String,
        cpuPercent: Double,
        physFootprintBytes: UInt64,
        uptimeSeconds: TimeInterval,
        workingDirectory: URL?,
        isOrphaned: Bool,
        processIdentity: ListenerProcessIdentity? = nil
    ) {
        self.pid = pid
        self.parentPID = parentPID
        self.name = name
        self.runtime = runtime
        self.commandHint = commandHint
        self.cpuPercent = cpuPercent
        self.physFootprintBytes = physFootprintBytes
        self.uptimeSeconds = uptimeSeconds
        self.workingDirectory = workingDirectory
        self.isOrphaned = isOrphaned
        self.processIdentity = processIdentity
    }
}

/// Samples dev runtimes without launching tools or reading their environment variables.
public final class OrphanProcessScanner: @unchecked Sendable {
    // Serialize scans as well as dictionary access so overlapping callers cannot
    // commit CPU baselines out of order. No mutable state escapes this lock.
    private let lock = NSLock()
    private nonisolated(unsafe) var previousCPUSamples: [Int32: (cpuNanoseconds: UInt64, uptime: TimeInterval)] = [:]
    private nonisolated(unsafe) var previousStartTimes: [Int32: TimeInterval] = [:]

    public nonisolated init() {}

    public nonisolated func scanOrphanedDevProcesses(excludedPIDs: Set<Int32> = []) -> [DevProcessInfo] {
        sampleHeadlessDevProcesses(excludedPIDs: excludedPIDs).filter(\.isOrphaned)
    }

    public nonisolated func sampleHeadlessDevProcesses(excludedPIDs: Set<Int32> = []) -> [DevProcessInfo] {
        lock.lock()
        defer { lock.unlock() }

        let selfPID = getpid()
        let currentUID = getuid()
        var processes: [Int32: (info: proc_taskallinfo, uptime: TimeInterval)] = [:]
        for pid in Self.allProcessIDs() where pid > 1 {
            var info = proc_taskallinfo()
            let size = Int32(MemoryLayout<proc_taskallinfo>.size)
            if proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &info, size) == size,
               info.pbsd.pbi_pid == UInt32(pid) {
                processes[pid] = (info, ProcessInfo.processInfo.systemUptime)
            }
        }

        let roots: Set<Int32> = [selfPID]
        var children: [Int32: [Int32]] = [:]
        for (pid, process) in processes {
            children[Int32(process.info.pbsd.pbi_ppid), default: []].append(pid)
        }
        var protectedPIDs = roots
        var pending = Array(roots)
        while let parent = pending.popLast() {
            for child in children[parent] ?? [] where protectedPIDs.insert(child).inserted {
                pending.append(child)
            }
        }
        protectedPIDs.formUnion(excludedPIDs)

        var samples: [Int32: (cpuNanoseconds: UInt64, uptime: TimeInterval)] = [:]
        var startTimes: [Int32: TimeInterval] = [:]
        var result: [DevProcessInfo] = []
        for (pid, process) in processes {
            let info = process.info
            guard info.pbsd.pbi_uid == currentUID, !protectedPIDs.contains(pid) else { continue }
            let path = Self.executablePath(pid: pid)
            guard !Self.isSystemDaemonPath(path) else { continue }
            let args = Self.commandArguments(pid: pid)
            let registeredName = Self.string(from: info.pbsd.pbi_name)
            let name = registeredName.isEmpty ? Self.string(from: info.pbsd.pbi_comm) : registeredName
            let classification = Self.isOrphanedDevProcess(
                pid: pid, parentPID: Int32(info.pbsd.pbi_ppid), uid: info.pbsd.pbi_uid,
                currentUID: currentUID, executablePath: path, processName: name,
                commandArgs: args, excludedPIDs: protectedPIDs, selfPID: selfPID
            )
            guard classification.isDev, let runtime = classification.runtime,
                  Self.hasUnprotectedAncestry(pid: pid, protectedRoots: roots) else { continue }

            let sampledAt = process.uptime
            let startTime = TimeInterval(info.pbsd.pbi_start_tvsec)
                + TimeInterval(info.pbsd.pbi_start_tvusec) / 1_000_000
            let cpuNanoseconds = info.ptinfo.pti_total_user + info.ptinfo.pti_total_system
            var cpuPercent = 0.0
            if previousStartTimes[pid] == startTime, let previous = previousCPUSamples[pid],
               sampledAt > previous.uptime, cpuNanoseconds >= previous.cpuNanoseconds {
                cpuPercent = max(0, Double(cpuNanoseconds - previous.cpuNanoseconds)
                    / (sampledAt - previous.uptime) / 1_000_000_000 * 100)
            }
            samples[pid] = (cpuNanoseconds, sampledAt)
            startTimes[pid] = startTime
            result.append(DevProcessInfo(
                pid: pid, parentPID: Int32(info.pbsd.pbi_ppid),
                name: name, runtime: runtime, commandHint: Self.commandHint(runtime: runtime, commandArgs: args),
                cpuPercent: cpuPercent, physFootprintBytes: Self.physicalFootprint(pid: pid),
                uptimeSeconds: max(0, Date().timeIntervalSince1970 - startTime),
                workingDirectory: Self.workingDirectory(pid: pid), isOrphaned: classification.isOrphaned,
                processIdentity: PortInspector.processIdentity(info.pbsd)
            ))
        }
        // Drop exited/excluded processes and reset baselines when a PID is reused.
        previousCPUSamples = samples
        previousStartTimes = startTimes
        return result.sorted {
            $0.physFootprintBytes == $1.physFootprintBytes
                ? $0.pid < $1.pid : $0.physFootprintBytes > $1.physFootprintBytes
        }
    }

    public nonisolated static func isSystemDaemonPath(_ path: String?) -> Bool {
        guard let path else { return false }
        let normalized = (path as NSString).standardizingPath
        return ["/System", "/usr/libexec", "/sbin", "/usr/sbin"].contains {
            normalized == $0 || normalized.hasPrefix($0 + "/")
        }
    }

    public nonisolated static func matchDevRuntime(
        processName: String, executablePath: String?, commandArgs: [String]
    ) -> String? {
        let names = [processName, executablePath, commandArgs.first].compactMap { $0 }
        let runtimes = names.compactMap { runtimeName($0) }
        guard let runtime = runtimes.first else { return nil }
        // A process title such as next-server is more descriptive than its node executable.
        if let specific = runtimes.first(where: { !["node", "bun", "python", "python3", "ruby"].contains($0) }) {
            return specific
        }
        if let target = commandTarget(commandArgs: commandArgs, runtime: runtime),
           let specific = runtimeName(target) {
            switch (runtime, specific) {
            case ("node", "vite"), ("node", "next-server"), ("node", "tsc"),
                 ("node", "tsx"), ("node", "esbuild"),
                 ("bun", "vite"), ("bun", "next-server"), ("bun", "tsc"),
                 ("bun", "tsx"), ("bun", "esbuild"),
                 ("python", "uvicorn"), ("python3", "uvicorn"), ("ruby", "rails"):
                return specific
            default: break
            }
        }
        return runtime
    }

    public nonisolated static func isOrphanedDevProcess(
        pid: Int32, parentPID: Int32, uid: uid_t, currentUID: uid_t,
        executablePath: String?, processName: String, commandArgs: [String],
        excludedPIDs: Set<Int32>, selfPID: Int32
    ) -> (isDev: Bool, isOrphaned: Bool, runtime: String?) {
        guard pid > 1, pid != selfPID, uid == currentUID,
              !excludedPIDs.contains(pid), !isSystemDaemonPath(executablePath),
              let runtime = matchDevRuntime(
                processName: processName, executablePath: executablePath, commandArgs: commandArgs
              ) else { return (false, false, nil) }
        return (true, parentPID == 1, runtime)
    }

    /// Re-reads live ownership, runtime, and ancestry; unavailable information fails closed.
    public nonisolated static func isSafeToTerminate(
        pid: Int32, excludedPIDs: Set<Int32> = [], selfPID: Int32 = getpid()
    ) -> Bool {
        safeTerminationInfo(pid: pid, excludedPIDs: excludedPIDs, selfPID: selfPID) != nil
    }

    @discardableResult
    public nonisolated static func terminateProcess(
        _ process: DevProcessInfo, force: Bool = false, excludedPIDs: Set<Int32> = []
    ) -> Bool {
        signalProcess(process, force: force, excludedPIDs: excludedPIDs)
    }

    @discardableResult
    public nonisolated static func terminateAllOrphans(
        _ orphans: [DevProcessInfo], force: Bool = false, excludedPIDs: Set<Int32> = []
    ) -> Int {
        var signaled: Set<Int32> = []
        for process in orphans where process.isOrphaned && !signaled.contains(process.pid) {
            if signalProcess(process, force: force, excludedPIDs: excludedPIDs) {
                signaled.insert(process.pid)
            }
        }
        return signaled.count
    }

    nonisolated static func matchesSelectedProcess(
        pid: Int32,
        expected: ListenerProcessIdentity?,
        current: ListenerProcessIdentity?,
        currentParentPID: Int32,
        selectedAsOrphan: Bool
    ) -> Bool {
        guard let expected, expected.pid == pid, expected.userID == getuid(), expected == current else { return false }
        return !selectedAsOrphan || currentParentPID == 1
    }

    private nonisolated static func signalProcess(
        _ process: DevProcessInfo, force: Bool, excludedPIDs: Set<Int32>
    ) -> Bool {
        let pid = process.pid
        let expected = process.processIdentity
        let requireOrphan = process.isOrphaned
        guard let expected, expected.pid == pid, expected.userID == getuid(),
              let checked = safeTerminationInfo(pid: pid, excludedPIDs: excludedPIDs, selfPID: getpid()),
              matchesSelectedProcess(pid: pid, expected: expected,
                                     current: PortInspector.processIdentity(checked),
                                     currentParentPID: Int32(checked.pbi_ppid), selectedAsOrphan: requireOrphan),
              let latest = bsdInfo(pid: pid),
              latest.pbi_ppid == checked.pbi_ppid,
              matchesSelectedProcess(pid: pid, expected: expected,
                                     current: PortInspector.processIdentity(latest),
                                     currentParentPID: Int32(latest.pbi_ppid), selectedAsOrphan: requireOrphan) else { return false }
        // Darwin signals address a PID; keep this last identity check next to kill.
        return Darwin.kill(pid, force ? SIGKILL : SIGTERM) == 0
    }

    private nonisolated static func safeTerminationInfo(
        pid: Int32, excludedPIDs: Set<Int32>, selfPID: Int32
    ) -> proc_bsdinfo? {
        guard pid > 1, pid != selfPID, pid != getpid(), !excludedPIDs.contains(pid),
              let info = bsdInfo(pid: pid), info.pbi_uid == getuid(),
              let path = executablePath(pid: pid), !isSystemDaemonPath(path),
              matchDevRuntime(processName: string(from: info.pbi_comm), executablePath: path,
                              commandArgs: commandArguments(pid: pid)) != nil else { return nil }
        let roots: Set<Int32> = [selfPID, getpid()]
        guard hasUnprotectedAncestry(pid: pid, protectedRoots: roots) else { return nil }
        return info
    }

    private nonisolated static func hasUnprotectedAncestry(pid: Int32, protectedRoots: Set<Int32>) -> Bool {
        var ancestor = pid
        var visited: Set<Int32> = []
        while ancestor > 1 {
            guard !protectedRoots.contains(ancestor), visited.insert(ancestor).inserted,
                  let parent = bsdInfo(pid: ancestor) else { return false }
            ancestor = Int32(parent.pbi_ppid)
        }
        return true
    }

    private nonisolated static func bsdInfo(pid: Int32) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 1, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_pid == UInt32(pid) else { return nil }
        return info
    }

    private nonisolated static func allProcessIDs() -> [Int32] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var capacity = Int(count) + 64
        for _ in 0..<3 {
            var pids = [Int32](repeating: 0, count: capacity)
            let filled = pids.withUnsafeMutableBytes {
                proc_listallpids($0.baseAddress, Int32($0.count))
            }
            guard filled > 0 else { return [] }
            if Int(filled) < capacity { return Array(pids.prefix(Int(filled))) }
            capacity *= 2
        }
        // An incomplete process tree cannot establish which descendants are protected.
        return []
    }

    private nonisolated static func executablePath(pid: Int32) -> String? {
        // PROC_PIDPATHINFO_MAXSIZE is a compound C macro unavailable to Swift.
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let size = UInt32(buffer.count)
        let length = buffer.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, size) }
        guard length > 0 else { return nil }
        let path = String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        return path.isEmpty ? nil : path
    }

    private nonisolated static func workingDirectory(pid: Int32) -> URL? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = string(from: info.pvi_cdir.vip_path)
        return path.hasPrefix("/") ? URL(fileURLWithPath: path, isDirectory: true) : nil
    }

    private nonisolated static func physicalFootprint(pid: Int32) -> UInt64 {
        var usage = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        return status == 0 ? usage.ri_phys_footprint : 0
    }

    private nonisolated static func commandArguments(pid: Int32) -> [String] {
        var mib = [CTL_KERN, KERN_ARGMAX]
        var argMax: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctl(&mib, 2, &argMax, &size, nil, 0) == 0, argMax > 0 else { return [] }
        var buffer = [UInt8](repeating: 0, count: Int(argMax))
        size = buffer.count
        mib = [CTL_KERN, KERN_PROCARGS2, pid]
        let status = buffer.withUnsafeMutableBytes { sysctl(&mib, 3, $0.baseAddress, &size, nil, 0) }
        guard status == 0, size > MemoryLayout<Int32>.size, size <= buffer.count else { return [] }
        let argc = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard argc > 0, Int(argc) <= size - MemoryLayout<Int32>.size else { return [] }
        var cursor = MemoryLayout<Int32>.size
        // Skip the executable path and padding, then read exactly argc strings.
        // KERN_PROCARGS2 also contains envp; nothing beyond argv is decoded or returned.
        while cursor < size, buffer[cursor] != 0 { cursor += 1 }
        while cursor < size, buffer[cursor] == 0 { cursor += 1 }
        var args: [String] = []
        for _ in 0..<Int(argc) {
            let start = cursor
            while cursor < size, buffer[cursor] != 0 { cursor += 1 }
            guard cursor < size else { return [] }
            args.append(String(decoding: buffer[start..<cursor], as: UTF8.self))
            cursor += 1
        }
        return args
    }

    private nonisolated static func string<T>(from value: T) -> String {
        withUnsafeBytes(of: value) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    private nonisolated static func runtimeName(_ value: String) -> String? {
        let name = (value as NSString).lastPathComponent.lowercased()
        let token = String(name.prefix { !$0.isWhitespace })
        switch token {
        case "node", "vite", "tsc", "esbuild", "tsx", "bun", "python", "python3",
             "cargo", "rustc", "uvicorn", "ruby", "rails": return token
        case "next", "next-server", "next-server.js", "next-server.mjs": return "next-server"
        case "vite.js", "vite.mjs": return "vite"
        case "tsc.js": return "tsc"
        case "tsx.js", "tsx.mjs": return "tsx"
        case "esbuild.js": return "esbuild"
        case "rails.rb": return "rails"
        default:
            if token.hasPrefix("python3."), token.dropFirst(8).allSatisfy({ $0.isNumber || $0 == "." }),
               token.count > 8 { return "python3" }
            if ["cli.js", "cli.mjs", "cli.cjs"].contains(token) {
                let components = value.lowercased().split(separator: "/")
                if components.contains("tsx") { return "tsx" }
                if components.contains("vite") { return "vite" }
            }
            return nil
        }
    }

    /// Select only a script, module, or subcommand, never inline code or option values.
    private nonisolated static func commandTarget(commandArgs: [String], runtime: String) -> String? {
        var index = 1
        let valueOptions: Set<String> = [
            "-r", "--require", "--import", "--loader", "--experimental-loader", "--conditions",
            "--inspect-port", "--input-type", "--title", "--env-file", "--env-file-if-exists",
            "--icu-data-dir", "--openssl-config", "--cwd", "--preload", "--config",
            "-W", "-X", "--check-hash-based-pycs", "-I", "-C", "-E", "--encoding"
        ]
        let flagOptions: Set<String> = [
            "-u", "-B", "-s", "-S", "-v", "-V", "-x", "-w", "--watch", "--check", "--test",
            "--inspect", "--inspect-brk", "--enable-source-maps", "--no-warnings",
            "--trace-warnings", "--no-deprecation", "--experimental-strip-types"
        ]
        while index < commandArgs.count {
            let arg = commandArgs[index]
            if ["-e", "--eval", "-p", "--print", "-c"].contains(arg)
                || arg.hasPrefix("--eval=") || arg.hasPrefix("--print=") { return nil }
            if ["python", "python3"].contains(runtime), arg.hasPrefix("-c") { return nil }
            if ["python", "python3"].contains(runtime), arg == "-E" { index += 1; continue }
            if arg == "-m", ["python", "python3"].contains(runtime) {
                return index + 1 < commandArgs.count ? commandArgs[index + 1] : nil
            }
            if arg == "--" {
                return index + 1 < commandArgs.count ? commandArgs[index + 1] : nil
            }
            if valueOptions.contains(arg) { index += 2; continue }
            if flagOptions.contains(arg) || (arg.hasPrefix("--") && arg.contains("=")) {
                index += 1
                continue
            }
            if arg.hasPrefix("-") { return nil }
            if runtime == "bun", ["run", "exec"].contains(arg) { index += 1; continue }
            return arg.contains("=") ? nil : arg
        }
        return nil
    }

    private nonisolated static func commandHint(runtime: String, commandArgs: [String]) -> String {
        let interpreter = commandArgs.first.flatMap { runtimeName($0) } ?? runtime
        guard let target = commandTarget(commandArgs: commandArgs, runtime: interpreter),
              !target.contains("://") else { return runtime }
        let basename = (target as NSString).lastPathComponent
        guard !basename.isEmpty, !basename.contains("="), !basename.contains("://"),
              !basename.contains(where: \.isWhitespace),
              !basename.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { return runtime }
        let hint = basename == runtime ? runtime : runtime + " · " + basename
        return hint.count > 80 ? String(hint.prefix(79)) + "…" : hint
    }
}
