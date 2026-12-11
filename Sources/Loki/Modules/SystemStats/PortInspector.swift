import AppKit
import Darwin
import Foundation

public struct ListeningPortInfo: Identifiable, Sendable, Hashable {
    public let id: String
    public let port: UInt16
    public let pid: Int32
    public let processName: String
    public let bundleIdentifier: String?
    public let bundleURL: URL?
    public let iconURL: URL?
    public let bindAddress: String
    public let isExposedToLAN: Bool
    public let workingDirectory: URL?
    public let parentProcessName: String?
    /// Current parents, ordered from the oldest observable ancestor to the direct parent.
    public let parentChain: [String]
    public let frameworkHint: String?
    public let urlString: String
    public let uptimeSeconds: TimeInterval?
    /// Identity captured with the listener row, so a later action cannot target a recycled PID.
    public let processIdentity: ListenerProcessIdentity?

    public nonisolated init(
        id: String,
        port: UInt16,
        pid: Int32,
        processName: String,
        bundleIdentifier: String?,
        bundleURL: URL? = nil,
        iconURL: URL?,
        bindAddress: String,
        isExposedToLAN: Bool,
        workingDirectory: URL?,
        parentProcessName: String?,
        frameworkHint: String?,
        urlString: String,
        uptimeSeconds: TimeInterval?,
        parentChain: [String] = [],
        processIdentity: ListenerProcessIdentity? = nil
    ) {
        self.id = id
        self.port = port
        self.pid = pid
        self.processName = processName
        self.bundleIdentifier = bundleIdentifier
        self.bundleURL = bundleURL
        self.iconURL = iconURL
        self.bindAddress = bindAddress
        self.isExposedToLAN = isExposedToLAN
        self.workingDirectory = workingDirectory
        self.parentProcessName = parentProcessName
        self.parentChain = parentChain
        self.frameworkHint = frameworkHint
        self.urlString = urlString
        self.uptimeSeconds = uptimeSeconds
        self.processIdentity = processIdentity
    }
}

public struct ListenerProcessIdentity: Hashable, Sendable {
    public let pid: Int32
    public let userID: uid_t
    public let startSeconds: Int64
    public let startMicroseconds: Int64

    public nonisolated init(pid: Int32, userID: uid_t, startSeconds: Int64, startMicroseconds: Int64) {
        self.pid = pid
        self.userID = userID
        self.startSeconds = startSeconds
        self.startMicroseconds = startMicroseconds
    }
}

public enum PortInspector: Sendable {
    /// A best-effort snapshot: inaccessible or vanished processes/sockets are skipped.
    public nonisolated static func scanListeningPorts() -> [ListeningPortInfo] {
        let now = Date().timeIntervalSince1970
        var results: [ListeningPortInfo] = []

        for pid in processIDs() where pid > 0 {
            guard !listeners(pid: pid).isEmpty,
                  let initialIdentity = processIdentity(pid: pid) else { continue }
            let listeners = listeners(pid: pid)
            guard !listeners.isEmpty,
                  let identity = processIdentity(pid: pid), identity == initialIdentity,
                  let info = taskInfo(pid: pid), processIdentity(info.pbsd) == identity else { continue }

            // NSRunningApplication is documented as thread safe; no NSWorkspace or NSImage access.
            // https://developer.apple.com/documentation/appkit/nsrunningapplication
            let application = NSRunningApplication(processIdentifier: pid)
            let name = processName(pid: pid, info: info, application: application) ?? "PID \(pid)"
            let directory = workingDirectory(pid: pid)
            let parents = parentProcesses(pid: pid, info: info)
            let commandLine = commandLine(pid: pid)
            let icon = iconURL(bundleURL: application?.bundleURL)
            let uptime = uptimeSeconds(info: info, now: now)

            for (port, listener) in listeners {
                results.append(ListeningPortInfo(
                    id: "\(pid)-\(port)",
                    port: port,
                    pid: pid,
                    processName: name,
                    bundleIdentifier: application?.bundleIdentifier,
                    bundleURL: application?.bundleURL,
                    iconURL: icon,
                    bindAddress: listener.address,
                    isExposedToLAN: listener.exposed,
                    workingDirectory: directory,
                    parentProcessName: parents.launcher,
                    frameworkHint: inferFrameworkHint(processName: name, commandLine: commandLine, port: port),
                    urlString: makeURLString(bindAddress: listener.address, port: port),
                    uptimeSeconds: uptime,
                    parentChain: parents.chain,
                    processIdentity: identity
                ))
            }
        }
        return results.sorted { $0.port == $1.port ? $0.pid < $1.pid : $0.port < $1.port }
    }

    public nonisolated static func normalizeBindAddress(_ raw: String) -> String {
        var address = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if address.hasPrefix("["), address.hasSuffix("]") {
            address = String(address.dropFirst().dropLast())
        }
        // Darwin accepts a scope suffix and embeds its index in the IPv6 bytes.
        // Parse the host alone so normalization preserves the URL's explicit scope.
        let scopeStart = address.firstIndex(of: "%")
        let host = scopeStart.map { String(address[..<$0]) } ?? address
        let scope = scopeStart.map { String(address[$0...]) } ?? ""
        var ipv6 = in6_addr()
        if host.withCString({ inet_pton(AF_INET6, $0, &ipv6) }) == 1 {
            let bytes = withUnsafeBytes(of: ipv6) { Array($0) }
            if bytes.prefix(10).allSatisfy({ $0 == 0 }), bytes[10] == 255, bytes[11] == 255 {
                return bytes.suffix(4).map(String.init).joined(separator: ".")
            }
            return (numericAddress(family: AF_INET6, address: &ipv6) ?? host) + scope
        }
        return address
    }

    /// Exposure describes the bind address, not firewall or network reachability.
    public nonisolated static func isExposedToLAN(bindAddress: String) -> Bool {
        let address = normalizeBindAddress(bindAddress)
        let host = address.split(separator: "%", maxSplits: 1).first.map(String.init) ?? ""
        return !host.isEmpty && host != "localhost" && host != "::1" && !host.hasPrefix("127.")
    }

    public nonisolated static func exposurePriority(bindAddress: String) -> Int {
        let address = normalizeBindAddress(bindAddress)
        if address == "0.0.0.0" { return 5 }
        if address == "::" { return 4 }
        if isExposedToLAN(bindAddress: address) { return 3 }
        if address.hasPrefix("127.") { return 2 }
        if address == "::1" || address.hasPrefix("::1%") { return 1 }
        return 0
    }

    public nonisolated static func makeURLString(bindAddress: String, port: UInt16) -> String {
        let address = normalizeBindAddress(bindAddress)
        let scheme = port == 443 || port == 8443 ? "https" : "http"
        let host: String
        if !isExposedToLAN(bindAddress: address) || address == "0.0.0.0" || address == "::" {
            host = "localhost"
        } else if address.contains(":") {
            host = "[\(address.replacingOccurrences(of: "%", with: "%25"))]"
        } else {
            host = address
        }
        return "\(scheme)://\(host):\(port)"
    }

    public nonisolated static func inferFrameworkHint(
        processName: String, commandLine: String?, port: UInt16
    ) -> String? {
        // A conventional port alone is not evidence of a particular framework.
        let text = "\(processName) \(commandLine ?? "")".lowercased()
        let characters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_.-"))
        let tokens = Set(text.components(separatedBy: characters.inverted).filter { !$0.isEmpty })
        if !tokens.isDisjoint(with: ["next", "next-server", "next.js"]) || text.contains("/next/dist/") {
            return "Next.js"
        }
        if !tokens.isDisjoint(with: ["vite", "vite.js", "vite-node"]) { return "Vite" }
        if tokens.contains(where: { $0 == "mlx" || $0.hasPrefix("mlx_lm") }) { return "MLX" }
        let frameworks: [(String, Set<String>)] = [
            ("Postgres", ["postgres", "postmaster"]),
            ("Redis", ["redis-server", "redis-stack-server"]),
            ("MySQL", ["mysqld", "mariadbd"]),
            ("Astro", ["astro", "astro.js"]),
            ("Remix", ["remix", "remix-serve"]),
            ("Webpack", ["webpack", "webpack-cli", "webpack-dev-server"]),
            ("FastAPI", ["fastapi"]),
            ("Django", ["django", "django-admin", "manage.py"]),
            ("Flask", ["flask"]),
            ("Rails", ["rails"]),
            ("Uvicorn", ["uvicorn"]),
            ("Bun", ["bun"]),
            ("Deno", ["deno"]),
            ("Node", ["node", "nodejs"])
        ]
        for (name, markers) in frameworks where !tokens.isDisjoint(with: markers) { return name }
        if tokens.contains(where: { token in
            token == "python" || (token.hasPrefix("python")
                && !token.dropFirst(6).isEmpty && token.dropFirst(6).allSatisfy { $0.isNumber || $0 == "." })
        }) { return "Python" }
        if tokens.contains("go") || text.contains("/go-build") { return "Go" }
        if tokens.contains("cargo") || tokens.contains("rustc") { return "Rust" }
        return nil
    }

    public nonisolated static func matchLauncherName(processName: String, bundleIdentifier: String?) -> String? {
        let name = processName.lowercased()
        let bundle = bundleIdentifier?.lowercased()
        let launchers: [(String, Set<String>, Set<String>)] = [
            ("Terminal", ["terminal"], ["com.apple.terminal"]),
            ("iTerm2", ["iterm", "iterm2"], ["com.googlecode.iterm2"]),
            ("Ghostty", ["ghostty"], ["com.mitchellh.ghostty"]),
            ("Warp", ["warp", "warpstable", "warppreview"], ["dev.warp.warp-stable", "dev.warp.warp-preview"]),
            ("Kitty", ["kitty"], ["net.kovidgoyal.kitty"]),
            ("Alacritty", ["alacritty"], ["org.alacritty"]),
            ("WezTerm", ["wezterm", "wezterm-gui"], ["com.github.wez.wezterm"]),
            ("Cursor", ["cursor", "cursor helper", "cursor helper (plugin)"], ["com.todesktop.230313mzl4w4u92"]),
            ("VS Code", ["code", "code helper", "code helper (plugin)", "visual studio code", "code - insiders"],
             ["com.microsoft.vscode", "com.microsoft.vscodeinsiders"]),
            ("Xcode", ["xcode"], ["com.apple.dt.xcode"]),
            ("Claude", ["claude", "claude code"], ["com.anthropic.claudefordesktop"]),
            ("Codex", ["codex"], ["com.openai.codex"]),
            ("Antigravity", ["antigravity", "antigravity helper", "antigravity helper (plugin)"],
             ["com.google.antigravity"])
        ]
        for (displayName, names, bundles) in launchers {
            if names.contains(name) || bundle.map({ bundles.contains($0) }) == true { return displayName }
        }
        return nil
    }

    public nonisolated static func isSafeToTerminate(pid: Int32, selfPID: Int32 = getpid()) -> Bool {
        pid > 1 && pid != selfPID
    }

    nonisolated static func matchesCurrentListener(
        expected: ListenerProcessIdentity?, expectedPort: UInt16,
        expectedAddress: String, current: ListenerProcessIdentity?,
        listeningAddresses: [UInt16: Set<String>], selfPID: Int32 = getpid()
    ) -> Bool {
        guard let expected, let current, expected.pid > 1, expected.pid != selfPID,
              expected.userID == getuid(), expected == current else { return false }
        return listeningAddresses[expectedPort]?.contains(normalizeBindAddress(expectedAddress)) == true
    }

    /// True means the termination request was accepted, not that exit has completed.
    @discardableResult
    public nonisolated static func terminatePortOwner(_ expected: ListeningPortInfo, force: Bool = false) -> Bool {
        let pid = expected.pid
        guard isSafeToTerminate(pid: pid), let expectedIdentity = expected.processIdentity,
              let firstIdentity = processIdentity(pid: pid),
              matchesCurrentListener(expected: expectedIdentity, expectedPort: expected.port,
                                     expectedAddress: expected.bindAddress, current: firstIdentity,
                                     listeningAddresses: listeners(pid: pid).mapValues(\.addresses)),
              let latestIdentity = processIdentity(pid: pid),
              latestIdentity == expectedIdentity else { return false }
        if let application = NSRunningApplication(processIdentifier: pid),
           force ? application.forceTerminate() : application.terminate() { return true }
        return kill(pid, force ? SIGKILL : SIGTERM) == 0
    }

    // MARK: - Native process inspection

    private nonisolated static func processIDs() -> [Int32] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var capacity = Int(count) + 32
        for _ in 0..<3 {
            guard capacity <= 1_048_576 else { return [] }
            var pids = [Int32](repeating: 0, count: capacity)
            let filled = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
            guard filled > 0 else { return [] }
            if Int(filled) < capacity { return Array(Set(pids.prefix(Int(filled)).filter { $0 > 0 })).sorted() }
            capacity *= 2
        }
        return []
    }

    private nonisolated static func fileDescriptors(pid: Int32) -> [proc_fdinfo] {
        let required = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard required > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var capacity = Int(required) / stride + 32
        for _ in 0..<3 {
            guard capacity * stride <= 16 * 1024 * 1024 else { return [] }
            var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: capacity)
            let bytes = descriptors.withUnsafeMutableBytes {
                proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
            }
            guard bytes > 0, Int(bytes) % stride == 0 else { return [] }
            if Int(bytes) < capacity * stride { return Array(descriptors.prefix(Int(bytes) / stride)) }
            capacity *= 2
        }
        return []
    }

    private nonisolated static func bindAddress(_ info: in_sockinfo) -> String? {
        if info.insi_vflag & UInt8(INI_IPV6) != 0 {
            var address = info.insi_laddr.ina_6
            guard var result = numericAddress(family: AF_INET6, address: &address) else { return nil }
            // Link-local IPv6 URLs need the interface scope, which inet_ntop does not include.
            let bytes = withUnsafeBytes(of: address) { Array($0) }
            if bytes[0] == 0xfe, bytes[1] & 0xc0 == 0x80, info.insi_v6.in6_ifindex > 0 {
                result += "%\(info.insi_v6.in6_ifindex)"
            }
            return normalizeBindAddress(result)
        }
        if info.insi_vflag & UInt8(INI_IPV4) != 0 {
            var address = info.insi_laddr.ina_46.i46a_addr4
            return numericAddress(family: AF_INET, address: &address)
        }
        return nil
    }

    private nonisolated static func numericAddress<T>(family: Int32, address: inout T) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        let converted = withUnsafePointer(to: &address) {
            inet_ntop(family, UnsafeRawPointer($0), &buffer, socklen_t(buffer.count)) != nil
        }
        return converted ? fixedString(buffer) : nil
    }

    nonisolated static func taskInfo(pid: Int32) -> proc_taskallinfo? {
        var info = proc_taskallinfo()
        let size = Int32(MemoryLayout<proc_taskallinfo>.stride)
        return proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &info, size) == size ? info : nil
    }

    nonisolated static func processIdentity(pid: Int32) -> ListenerProcessIdentity? {
        guard pid > 1 else { return nil }
        var process = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &process, size) == size,
              Int32(process.pbi_pid) == pid else { return nil }
        return processIdentity(process)
    }

    nonisolated static func processIdentity(_ process: proc_bsdinfo) -> ListenerProcessIdentity? {
        guard process.pbi_pid > 1, process.pbi_start_tvsec > 0, process.pbi_start_tvusec < 1_000_000 else { return nil }
        return ListenerProcessIdentity(pid: Int32(process.pbi_pid), userID: process.pbi_uid,
                                       startSeconds: Int64(process.pbi_start_tvsec),
                                       startMicroseconds: Int64(process.pbi_start_tvusec))
    }

    private struct ListenerSockets {
        var address: String
        var addresses: Set<String>
        var exposed: Bool
    }

    private nonisolated static func listeners(pid: Int32) -> [UInt16: ListenerSockets] {
        var found: [UInt16: ListenerSockets] = [:]
        for descriptor in fileDescriptors(pid: pid) where descriptor.proc_fdtype == PROX_FDTYPE_SOCKET {
            var socket = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.stride)
            guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDSOCKETINFO, &socket, size) == size,
                  socket.psi.soi_kind == SOCKINFO_TCP,
                  socket.psi.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN else { continue }
            let internet = socket.psi.soi_proto.pri_tcp.tcpsi_ini
            let port = UInt16(bigEndian: UInt16(truncatingIfNeeded: internet.insi_lport))
            guard port > 0, let address = bindAddress(internet) else { continue }
            let exposed = isExposedToLAN(bindAddress: address)
            if let previous = found[port] {
                let priority = exposurePriority(bindAddress: address)
                let previousPriority = exposurePriority(bindAddress: previous.address)
                let preferred = priority > previousPriority
                    || (priority == previousPriority && address < previous.address)
                found[port] = ListenerSockets(address: preferred ? address : previous.address,
                                              addresses: previous.addresses.union([address]),
                                              exposed: exposed || previous.exposed)
            } else {
                found[port] = ListenerSockets(address: address, addresses: [address], exposed: exposed)
            }
        }
        return found
    }

    private nonisolated static func processName(
        pid: Int32, info: proc_taskallinfo?, application: NSRunningApplication?
    ) -> String? {
        if let name = application?.localizedName, !name.isEmpty { return name }
        // PROC_PIDPATHINFO_MAXSIZE is (4 * MAXPATHLEN), a macro Swift cannot import.
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let count = path.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
        if count > 0, let executable = fixedString(path) {
            return URL(fileURLWithPath: executable).lastPathComponent
        }
        if let info {
            return fixedString(info.pbsd.pbi_name) ?? fixedString(info.pbsd.pbi_comm)
        }
        return nil
    }

    private nonisolated static func workingDirectory(pid: Int32) -> URL? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size,
              let path = fixedString(info.pvi_cdir.vip_path), path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    private nonisolated static func parentProcesses(pid: Int32, info: proc_taskallinfo?) -> (chain: [String], launcher: String?) {
        guard var child = info?.pbsd else { return ([], nil) }
        var visited: Set<Int32> = [pid]
        var names: [String] = []
        var launcher: String?
        var directParent: String?
        while let parent = Int32(exactly: child.pbi_ppid), parent > 0, visited.insert(parent).inserted {
            if parent == 1 {
                names.append("macOS (launchd)")
                break
            }
            guard let parentInfo = taskInfo(pid: parent), parentInfo.pbsd.pbi_pid == child.pbi_ppid,
                  (parentInfo.pbsd.pbi_start_tvsec, parentInfo.pbsd.pbi_start_tvusec) <= (child.pbi_start_tvsec, child.pbi_start_tvusec)
            else {
                names.append("PID \(parent)")
                break
            }
            let application = NSRunningApplication(processIdentifier: parent)
            let name = processName(pid: parent, info: parentInfo, application: application) ?? "PID \(parent)"
            let knownApp = matchLauncherName(processName: name, bundleIdentifier: application?.bundleIdentifier)
            names.append(application?.activationPolicy == .regular ? knownApp ?? name : name)
            if directParent == nil { directParent = name }
            if launcher == nil { launcher = knownApp ?? (application?.bundleURL?.pathExtension == "app" ? name : nil) }
            child = parentInfo.pbsd
        }
        return (Array(names.reversed()), launcher ?? directParent)
    }

    private nonisolated static func uptimeSeconds(info: proc_taskallinfo?, now: TimeInterval) -> TimeInterval? {
        guard let info, info.pbsd.pbi_start_tvsec > 0, info.pbsd.pbi_start_tvusec < 1_000_000 else { return nil }
        let start = TimeInterval(info.pbsd.pbi_start_tvsec) + TimeInterval(info.pbsd.pbi_start_tvusec) / 1_000_000
        return start <= now ? now - start : nil
    }

    private nonisolated static func iconURL(bundleURL: URL?) -> URL? {
        guard let bundleURL, let bundle = Bundle(url: bundleURL),
              let name = bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String, !name.isEmpty else { return nil }
        let resource = (name as NSString).deletingPathExtension
        let fileExtension = (name as NSString).pathExtension
        return bundle.url(forResource: resource, withExtension: fileExtension.isEmpty ? "icns" : fileExtension)
    }

    private nonisolated static func commandLine(pid: Int32) -> String? {
        var limitMIB: [Int32] = [CTL_KERN, KERN_ARGMAX]
        var argumentLimit: Int32 = 0
        var limitSize = MemoryLayout<Int32>.size
        guard sysctl(&limitMIB, u_int(limitMIB.count), &argumentLimit, &limitSize, nil, 0) == 0,
              limitSize == MemoryLayout<Int32>.size,
              argumentLimit > MemoryLayout<Int32>.size, argumentLimit <= 16 * 1024 * 1024 else { return nil }

        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var buffer = [UInt8](repeating: 0, count: Int(argumentLimit))
        var size = buffer.count
        let status = buffer.withUnsafeMutableBytes { sysctl(&mib, u_int(mib.count), $0.baseAddress, &size, nil, 0) }
        guard status == 0, size > MemoryLayout<Int32>.size, size <= buffer.count else { return nil }
        let argc = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard argc > 0, Int(argc) <= size - MemoryLayout<Int32>.size else { return nil }

        // KERN_PROCARGS2: argc, executable path, NUL padding, argv, then environment.
        // Stop after argc entries so environment values never enter inference.
        var cursor = MemoryLayout<Int32>.size
        while cursor < size, buffer[cursor] != 0 { cursor += 1 }
        guard cursor < size else { return nil }
        while cursor < size, buffer[cursor] == 0 { cursor += 1 }
        var arguments: [String] = []
        for _ in 0..<Int(argc) {
            guard cursor < size else { return nil }
            let start = cursor
            while cursor < size, buffer[cursor] != 0 { cursor += 1 }
            guard cursor < size else { return nil }
            arguments.append(String(decoding: buffer[start..<cursor], as: UTF8.self))
            cursor += 1
        }
        return arguments.joined(separator: " ")
    }

    private nonisolated static func fixedString<T>(_ value: T) -> String? {
        withUnsafeBytes(of: value) { bytes in
            guard let end = bytes.firstIndex(of: 0), end > 0 else { return nil }
            return String(bytes: bytes[..<end], encoding: .utf8)
        }
    }

    private nonisolated static func fixedString(_ bytes: [CChar]) -> String? {
        guard let end = bytes.firstIndex(of: 0), end > 0 else { return nil }
        return String(bytes: bytes[..<end].map { UInt8(bitPattern: $0) }, encoding: .utf8)
    }
}
