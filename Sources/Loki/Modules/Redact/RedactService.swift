import AppKit
import Foundation
import Observation
import os

/// `~/.claude/settings.json` edits that point Claude Code at the proxy and back.
/// Pure transforms; `RedactService` does the reading and writing.
enum ClaudeCodeSettings {
    static let baseURLKey = "ANTHROPIC_BASE_URL"
    /// Claude Code turns MCP tool search off for a non-Anthropic base URL; keep it on.
    static let toolSearchKey = "ENABLE_TOOL_SEARCH"

    static func isConnected(_ settings: [String: Any], proxyURL: String) -> Bool {
        (settings["env"] as? [String: Any])?[baseURLKey] as? String == proxyURL
    }

    /// Settings routed through `proxyURL`, plus the values that were replaced so
    /// `disconnected` can put them back (a missing key is simply removed again).
    static func connected(_ settings: [String: Any], proxyURL: String) -> (settings: [String: Any], previous: [String: String]) {
        var settings = settings
        var env = settings["env"] as? [String: Any] ?? [:]
        var previous: [String: String] = [:]
        for key in [baseURLKey, toolSearchKey] {
            if let value = env[key] as? String, value != proxyURL { previous[key] = value }
        }
        env[baseURLKey] = proxyURL
        env[toolSearchKey] = "true"
        settings["env"] = env
        return (settings, previous)
    }

    /// The running listener has a fixed upstream. Leave a newly configured address alone.
    static func connectionForRunningProxy(_ settings: [String: Any], proxyURL: String, listeningUpstream: URL)
        -> (settings: [String: Any], previous: [String: String])? {
        let next = connected(settings, proxyURL: proxyURL)
        guard isConnected(settings, proxyURL: proxyURL)
                || upstream(previous: next.previous) == listeningUpstream else { return nil }
        return next
    }

    /// Undoes `connected`. Leaves the file alone if someone has since pointed
    /// Claude Code elsewhere.
    static func disconnected(_ settings: [String: Any], proxyURL: String, previous: [String: String]) -> [String: Any] {
        guard isConnected(settings, proxyURL: proxyURL), var env = settings["env"] as? [String: Any] else { return settings }
        var settings = settings
        for key in [baseURLKey, toolSearchKey] { env[key] = previous[key] }
        if env.isEmpty { settings.removeValue(forKey: "env") } else { settings["env"] = env }
        return settings
    }

    /// Where requests go next: the base URL Claude Code had before, else Anthropic.
    static func upstream(previous: [String: String]) -> URL {
        previous[baseURLKey].flatMap(URL.init(string:)).flatMap { $0.scheme == nil ? nil : $0 }
            ?? URL(string: "https://api.anthropic.com")!
    }
}

/// Redact page: hides keys and tokens from Claude Code by routing it through
/// `RedactProxy`. On: start the proxy, then point Claude Code at it. Off or quit:
/// put Claude Code's settings back, then stop. Secrets go to `SecretVault`.
@Observable
@MainActor
final class RedactService {
    static let shared = RedactService()

    static let port: UInt16 = 8128
    static let proxyURL = "http://127.0.0.1:\(port)"
    private static let enabledKey = "redact.enabled"
    private static let claudeKey = "redact.claudeCode"
    private static let codexKey = "redact.codex"
    /// The ChatGPT app, which runs Codex inside it.
    static let chatGPTBundleId = "com.openai.codex"
    private static let previousEnvKey = "redact.previousEnv"
    private static let previousCodexKey = "redact.previousCodexProvider"
    /// Whether Codex is meant to go through Loki, and since when. Quitting Loki puts the
    /// file back and launching reconnects it, but a Codex that loaded the route keeps
    /// it: only a real change (a switch) means Codex must be reopened.
    private static let codexRoutedKey = "redact.codexRouted"
    private static let codexRouteSinceKey = "redact.codexRouteSince"
    private static let patternsKey = "redact.customPatterns"
    private static let hiddenByHourKey = "redact.hiddenByHour"

    /// A pattern you add on the Redact page; runs after the built-ins.
    struct CustomPattern: Codable, Identifiable, Equatable {
        var id = UUID()
        var name: String
        var pattern: String
    }

    var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            defaults.set(isEnabled, forKey: Self.enabledKey)
            isEnabled ? turnOn() : turnOff()
            askToRestart(claude: claudeEnabled, codex: codexEnabled)
        }
    }

    /// Route Claude Code through Loki while Redact is on.
    var claudeEnabled: Bool {
        didSet {
            guard claudeEnabled != oldValue else { return }
            defaults.set(claudeEnabled, forKey: Self.claudeKey)
            guard isRunning else { return }
            if claudeEnabled { connectClaude() } else { restoreClaudeSettings(); isGuardingClaude = false; claudeProblem = nil }
            askToRestart(claude: true, codex: false)
        }
    }

    /// Route Codex (Terminal and the ChatGPT app) through Loki while Redact is on.
    var codexEnabled: Bool {
        didSet {
            guard codexEnabled != oldValue else { return }
            defaults.set(codexEnabled, forKey: Self.codexKey)
            guard isRunning else { return }
            if codexEnabled { connectCodex() } else { restoreCodexSettings(); noteCodexRoute(false); isGuardingCodex = false; codexProblem = nil }
            askToRestart(claude: false, codex: true)
        }
    }

    /// Listening on the local port (Claude Code and Codex both stay served while
    /// it is, so a session started before a switch keeps working until restarted).
    private(set) var isRunning = false
    /// Claude Code's settings point here.
    private(set) var isGuardingClaude = false
    /// Codex's config points here.
    private(set) var isGuardingCodex = false
    /// Why Redact isn't running while on (plain words, shown on the page).
    private(set) var problem: String?
    /// Why Claude Code isn't covered; Codex may still be.
    private(set) var claudeProblem: String?
    /// Why Codex isn't covered; Claude Code may still be.
    private(set) var codexProblem: String?
    /// The ChatGPT app was open before Codex's config last changed: Codex reads it
    /// only at launch, so the app keeps its old route until it is reopened.
    private(set) var chatGPTNeedsRestart = false
    /// The real app only: tests must never quit the user's ChatGPT or sessions.
    @ObservationIgnored private var asksToRestart = false
    /// Apps and Terminal sessions still on the old route after a switch, shown as
    /// a confirmation: they read the route only when they start.
    var restartPrompt: RestartPrompt?

    struct RestartPrompt: Equatable {
        struct Session: Equatable { let pid: Int32; let name: String }
        var chatGPT: Bool
        var sessions: [Session]

        var message: String {
            var lines = ["Codex and Claude Code read this setting only when they start."]
            if chatGPT { lines.append("· ChatGPT quits and reopens.") }
            if !sessions.isEmpty {
                let names = Array(Set(sessions.map(\.name))).sorted().joined(separator: ", ")
                let count = sessions.count == 1 ? "1 Terminal session" : "\(sessions.count) Terminal sessions"
                lines.append("· \(count) (\(names)) quit. Resume with claude -c or codex resume --last.")
            }
            return lines.joined(separator: "\n")
        }
    }
    private(set) var requestCount = 0
    private(set) var hiddenCount = 0
    private(set) var entries: [SecretVault.Entry] = []
    @ObservationIgnored private var entriesRefresh: Task<Void, Never>?
    /// Hidden counts per hour (hours since 1970), last 24 h only, kept across launches.
    private(set) var hiddenByHour: [Int: Int] = [:]
    var hiddenLastDay: Int { Self.lastDay(hiddenByHour, at: Date()) }

    private(set) var patterns: [CustomPattern] = []

    var draftName = ""
    var draftValue = ""
    var draftPatternName = ""
    var draftPattern = ""
    var patternProblem: String?
    var isConfirmingClear = false

    let vault: SecretVault
    private let defaults: UserDefaults
    /// Compiled `patterns`, read by the proxy on its own queue.
    private let customRules = OSAllocatedUnfairLock<[SecretRedactor.Rule]>(initialState: [])
    private var proxy: RedactProxy?
    /// On/off and settings.json writes; the proxy logs each request in the same category.
    private let log = Logger(subsystem: "com.uday.loki", category: "redact")

    private convenience init() {
        self.init(vault: SecretVault(), defaults: .standard)
        asksToRestart = true
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in RedactService.shared.updateChatGPTNeedsRestart() }
            }
        }
    }

    init(vault: SecretVault, defaults: UserDefaults) {
        self.vault = vault
        self.defaults = defaults
        isEnabled = defaults.bool(forKey: Self.enabledKey)
        claudeEnabled = defaults.object(forKey: Self.claudeKey) as? Bool ?? true
        codexEnabled = defaults.object(forKey: Self.codexKey) as? Bool ?? true
        entries = vault.entries()
        let hours = defaults.dictionary(forKey: Self.hiddenByHourKey) as? [String: Int] ?? [:]
        hiddenByHour = Dictionary(uniqueKeysWithValues: hours.compactMap { key, count in Int(key).map { ($0, count) } })
        let saved = defaults.data(forKey: Self.patternsKey)
            .flatMap { try? JSONDecoder().decode([CustomPattern].self, from: $0) } ?? []
        setPatterns(saved)
    }

    static var settingsURL: URL {
        let env = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        let dir = env.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true)
        return dir.appendingPathComponent("settings.json").resolvingSymlinksInPath()   // dotfile repos symlink it
    }

    private static var codexDirectory: URL {
        let env = ProcessInfo.processInfo.environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : $0 }
        return env.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
    }

    /// `$CODEX_HOME/config.toml`, else `~/.codex/config.toml`: read by Codex in
    /// Terminal and by the ChatGPT app alike.
    static var codexConfigURL: URL {
        codexDirectory.appendingPathComponent("config.toml").resolvingSymlinksInPath()
    }

    /// Codex has run at least once (its folder exists); otherwise it is left alone.
    static var isCodexInstalled: Bool {
        FileManager.default.fileExists(atPath: codexConfigURL.deletingLastPathComponent().path)
    }

    /// App launch. Off: undo a connection a crash left behind, so neither Claude
    /// Code nor Codex points at a closed port.
    func start() {
        updateChatGPTNeedsRestart()
        log.notice("launch · Redact \(self.isEnabled ? "on" : "off", privacy: .public) · \(self.entries.count) saved secrets · \(self.patterns.count) custom patterns")
        if isEnabled {
            turnOn()
        } else {
            restoreClaudeSettings()
            restoreCodexSettings()
        }
    }

    /// App quit: Claude Code and Codex go back to talking to their APIs directly;
    /// the switch stays on and reconnects next launch.
    func shutdown() {
        log.notice("quit")
        restoreClaudeSettings()
        restoreCodexSettings()
        proxy?.stop()
        proxy = nil
    }

    // MARK: - On / off

    private func turnOn() {
        guard proxy == nil else { return }
        problem = nil
        let settings = readSettings() ?? [:]   // unreadable: reported when Claude Code connects
        problem = nil
        claudeProblem = nil
        let previous = ClaudeCodeSettings.isConnected(settings, proxyURL: Self.proxyURL)
            ? savedPrevious
            : ClaudeCodeSettings.connected(settings, proxyURL: Self.proxyURL).previous
        let upstream = ClaudeCodeSettings.upstream(previous: previous)
        let codexConfig = Self.codexConfigURL
        let codexState = Self.codexDirectory.appendingPathComponent("state_5.sqlite")
        log.notice("turning on · upstream \(upstream.host ?? "?", privacy: .public) · settings \(Self.settingsURL.path, privacy: .public)")
        let vault = vault
        let customRules = customRules
        do {
            let proxy = try RedactProxy(
                port: Self.port,
                upstream: upstream,
                routesCodex: true,   // always: a Codex installed or switched on later, or started before a switch off, still works
                codexGateway: { (try? String(contentsOf: codexConfig, encoding: .utf8)).flatMap(CodexSettings.gateway) },
                redact: { body in
                    SecretRedactor.redactJSON(body, known: vault.known, custom: customRules.withLock { $0 },
                                              reference: vault.reference(for:type:))
                },
                restore: { input, kind in SecretRedactor.restore(input, as: kind, known: vault.known) },
                onRequest: { [weak self] caught, body, tool in
                    let sawReference: Bool
                    if body.range(of: vault.referencePrefix) != nil {
                        let date = Date()
                        let folder = RedactRequestFolder.resolve(in: body, codexState: codexState)
                        sawReference = vault.noteSeen(in: body, at: date, folder: folder, tool: tool)
                    } else {
                        sawReference = false
                    }
                    Task { @MainActor in await self?.record(caught, sawReference: sawReference) }
                })
            self.proxy = proxy
            let id = ObjectIdentifier(proxy)
            proxy.start { result in Task { @MainActor in RedactService.shared.listenerReady(result, previous: previous, proxy: id) } }
        } catch {
            log.error("couldn't create the listener: \(error.localizedDescription, privacy: .public)")
            problem = "Loki couldn't open its local port, so Claude Code and Codex were left as they were."
            restoreClaudeSettings()   // a crash may have left them pointing here
            restoreCodexSettings()
        }
    }

    /// The listener's state for `proxy` (a callback from a proxy since replaced is dropped).
    private func listenerReady(_ result: Result<UInt16, Error>, previous: [String: String], proxy id: ObjectIdentifier) {
        guard isEnabled, let proxy, ObjectIdentifier(proxy) == id else { return }
        switch result {
        case .success:
            guard !isRunning else { return }
            isRunning = true
            pendingPrevious = previous
            if claudeEnabled { connectClaude() } else { restoreClaudeSettings() }
            if codexEnabled { connectCodex() } else { restoreCodexSettings() }
        case .failure(let error):
            log.error("port \(Self.port) unavailable: \(error.localizedDescription, privacy: .public)")
            problem = "Port \(Self.port) is in use by another app, so Claude Code and Codex were left as they were."
            restoreClaudeSettings()   // a crash may have left them pointing here
            restoreCodexSettings()
            stopProxy()
        }
    }

    private func turnOff() {
        log.notice("turning off")
        restoreClaudeSettings()
        restoreCodexSettings()
        noteCodexRoute(false)
        stopProxy()
        problem = nil
        claudeProblem = nil
        codexProblem = nil
    }

    private func stopProxy() {
        proxy?.stop()
        proxy = nil
        isRunning = false
        isGuardingClaude = false
        isGuardingCodex = false
    }

    /// Claude Code's earlier base URL, captured when the proxy started (its upstream).
    private var pendingPrevious: [String: String] = [:]

    /// Points Claude Code at the proxy. A problem leaves it as it was, Codex unaffected.
    private func connectClaude() {
        isGuardingClaude = false
        claudeProblem = nil
        guard let settings = readSettings() else { return }
        let wasConnected = ClaudeCodeSettings.isConnected(settings, proxyURL: Self.proxyURL)
        let listeningUpstream = ClaudeCodeSettings.upstream(previous: pendingPrevious)
        guard let connection = ClaudeCodeSettings.connectionForRunningProxy(settings, proxyURL: Self.proxyURL,
                                                                            listeningUpstream: listeningUpstream) else {
            claudeProblem = "Claude Code now uses another address. Turn Redact off and on to keep it behind Loki."
            return
        }
        guard writeSettings(connection.settings) else {
            claudeProblem = "Claude Code's settings file couldn't be saved, so it was left as it was."
            return
        }
        if !wasConnected { savedPrevious = connection.previous }
        isGuardingClaude = true
        log.notice("on · Claude Code points at \(Self.proxyURL, privacy: .public)\(wasConnected ? " (already did)" : "", privacy: .public) · restart open sessions to use it")
    }

    func updateChatGPTNeedsRestart() {
        let since = defaults.double(forKey: Self.codexRouteSinceKey)
        guard since > 0 else { return chatGPTNeedsRestart = false }
        chatGPTNeedsRestart = NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == Self.chatGPTBundleId && ($0.launchDate ?? .distantPast).timeIntervalSince1970 < since
        }
    }

    /// Records a real change of Codex's route (not a quit and relaunch of Loki).
    private func noteCodexRoute(_ routed: Bool) {
        guard defaults.bool(forKey: Self.codexRoutedKey) != routed else { return }
        defaults.set(routed, forKey: Self.codexRoutedKey)
        defaults.set(Date().timeIntervalSince1970, forKey: Self.codexRouteSinceKey)
        updateChatGPTNeedsRestart()
    }

    /// After a switch: ask before restarting what is running on the old route.
    private func askToRestart(claude: Bool, codex: Bool) {
        guard asksToRestart else { return }
        let chatGPT = codex && NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == Self.chatGPTBundleId }
        let sessions = Self.terminalSessions(claude: claude, codex: codex)
        restartPrompt = chatGPT || !sessions.isEmpty ? RestartPrompt(chatGPT: chatGPT, sessions: sessions) : nil
    }

    /// "Restart now" on the prompt.
    func applyRestart() {
        guard let prompt = restartPrompt else { return }
        restartPrompt = nil
        for session in prompt.sessions {
            log.notice("quitting \(session.name, privacy: .public) session \(session.pid) so it picks up the new route")
            DeveloperAgentMonitor.terminatePID(session.pid)
        }
        if prompt.chatGPT { reopenChatGPT() }
    }

    /// Terminal `claude` and `codex` processes. The Claude desktop app's sessions are
    /// left out (it sets its own base URL, so Redact never covers it), and so is the
    /// Codex inside the ChatGPT app, which quits with the app.
    nonisolated static func terminalSessions(claude: Bool, codex: Bool) -> [RestartPrompt.Session] {
        let capacity = proc_listallpids(nil, 0)
        guard capacity > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(capacity) * 2)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size))
        var path = [CChar](repeating: 0, count: 4096)
        var found: [RestartPrompt.Session] = []
        for pid in pids.prefix(Int(max(count, 0))) where pid > 0 && pid != getpid() {
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { continue }
            let executable = String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            guard !executable.contains(".app/"), !executable.contains("/Application Support/Claude/") else { continue }
            switch (executable as NSString).lastPathComponent {
            case "claude" where claude: found.append(.init(pid: pid, name: "Claude Code"))
            case "codex" where codex: found.append(.init(pid: pid, name: "Codex"))
            default: break
            }
        }
        return found
    }

    /// Quit ChatGPT and reopen it in the background. If it refuses to quit (it
    /// can ask first), it stays open on its old route and the page says so.
    private func reopenChatGPT() {
        guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == Self.chatGPTBundleId }),
              let url = app.bundleURL else { return }
        log.notice("reopening ChatGPT so Codex uses its new route")
        app.terminate()
        Task { @MainActor in
            for _ in 0..<150 where !app.isTerminated { try? await Task.sleep(for: .milliseconds(200)) }
            guard app.isTerminated else {
                log.notice("ChatGPT didn't quit; it keeps its old route until reopened")
                return
            }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            updateChatGPTNeedsRestart()
        }
    }

    func record(_ caught: [String: Int], sawReference: Bool) async {
        requestCount += 1
        if !caught.isEmpty {
            let hidden = caught.values.reduce(0, +)
            hiddenCount += hidden
            hiddenByHour = Self.adding(hidden, to: hiddenByHour, at: Date())
            defaults.set(Dictionary(uniqueKeysWithValues: hiddenByHour.map { (String($0.key), $0.value) }),
                         forKey: Self.hiddenByHourKey)
        }
        if sawReference || !caught.isEmpty { await refreshEntries().value }
    }

    static func hour(_ date: Date) -> Int { Int(date.timeIntervalSince1970 / 3600) }

    /// Adds to this hour's bucket and drops buckets older than 24 hours.
    static func adding(_ count: Int, to buckets: [Int: Int], at date: Date) -> [Int: Int] {
        let now = hour(date)
        var out = buckets.filter { $0.key > now - 24 }
        out[now, default: 0] += count
        return out
    }

    static func lastDay(_ buckets: [Int: Int], at date: Date) -> Int {
        let now = hour(date)
        return buckets.filter { $0.key > now - 24 && $0.key <= now }.values.reduce(0, +)
    }

    // MARK: - Secrets

    /// Keep showing the saved rows while refreshing file metadata off the main thread.
    @discardableResult
    func refreshEntries() -> Task<Void, Never> {
        entriesRefresh?.cancel()
        let task = Task.detached(priority: .utility) { [weak self, vault] in
            guard !Task.isCancelled else { return }
            let refreshed = vault.entries()
            await MainActor.run {
                guard !Task.isCancelled else { return }
                self?.entries = refreshed
            }
        }
        entriesRefresh = task
        return task
    }

    var canAddDraft: Bool { draftValue.trimmingCharacters(in: .whitespacesAndNewlines).count >= 8 }

    /// A secret you name yourself (a PAPI key with no telltale prefix): hidden
    /// from then on wherever it appears.
    func addDraft() {
        let value = draftValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count >= 8 else { return }
        let name = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = vault.reference(for: value, type: name.isEmpty ? "SECRET" : name)
        draftName = ""
        draftValue = ""
        refreshEntries()
    }

    func remove(_ entry: SecretVault.Entry) {
        vault.remove(entry.id)
        entries.removeAll { $0.id == entry.id }
        refreshEntries()
    }

    func removeAll() {
        entriesRefresh?.cancel()
        vault.removeAll()
        entries = []
    }

    // MARK: - Your patterns

    func addPattern() {
        let pattern = draftPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = draftPatternName.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try SecretRedactor.customRule(name: name, pattern: pattern)
        } catch {
            patternProblem = error.message
            return
        }
        setPatterns(patterns + [CustomPattern(name: name.isEmpty ? "Custom" : name, pattern: pattern)])
        draftPatternName = ""
        draftPattern = ""
        patternProblem = nil
    }

    func removePattern(_ pattern: CustomPattern) {
        setPatterns(patterns.filter { $0.id != pattern.id })
    }

    private func setPatterns(_ list: [CustomPattern]) {
        patterns = list
        defaults.set(try? JSONEncoder().encode(list), forKey: Self.patternsKey)
        let compiled = list.compactMap { try? SecretRedactor.customRule(name: $0.name, pattern: $0.pattern) }
        if compiled.count < list.count { log.error("\(list.count - compiled.count) saved patterns fail the checks now and are skipped") }
        customRules.withLock { $0 = compiled }
    }

    func copyReference(_ entry: SecretVault.Entry) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(entry.reference, forType: .string)
    }

    // MARK: - Claude Code settings

    private var savedPrevious: [String: String] {
        get { defaults.dictionary(forKey: Self.previousEnvKey) as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: Self.previousEnvKey) }
    }

    private func restoreClaudeSettings() {
        guard let settings = readSettings(), ClaudeCodeSettings.isConnected(settings, proxyURL: Self.proxyURL) else { return }
        if writeSettings(ClaudeCodeSettings.disconnected(settings, proxyURL: Self.proxyURL, previous: savedPrevious)) {
            savedPrevious = [:]
            log.notice("Claude Code settings restored")
        }
    }

    /// nil (and `claudeProblem` set) when the file exists but isn't a JSON object:
    /// never overwrite a file we can't read.
    private func readSettings() -> [String: Any]? {
        let url = Self.settingsURL
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        guard let data = try? Data(contentsOf: url) else {
            log.error("can't read \(url.path, privacy: .public)")
            claudeProblem = "Claude Code's settings file couldn't be read, so it was left alone."
            return nil
        }
        if data.isEmpty { return [:] }
        guard let settings = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            log.error("\(url.path, privacy: .public) isn't a JSON object; left alone")
            claudeProblem = "Claude Code's settings file isn't valid, so it was left alone."
            return nil
        }
        return settings
    }

    /// Keeps a copy of the previous file next to it (`settings.json.loki-backup`).
    private func writeSettings(_ settings: [String: Any]) -> Bool {
        let url = Self.settingsURL
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: url.path) {
            let backup = url.appendingPathExtension("loki-backup")
            try? fm.removeItem(at: backup)
            do { try fm.copyItem(at: url, to: backup) } catch { log.error("backup failed: \(error.localizedDescription, privacy: .public)") }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else {
            log.error("settings couldn't be encoded; nothing written")
            return false
        }
        do {
            try data.write(to: url, options: .atomic)
            log.notice("saved \(url.path, privacy: .public) · env now \((settings["env"] as? [String: Any])?.keys.sorted() ?? [], privacy: .public)")
            return true
        } catch {
            log.error("couldn't save \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    // MARK: - Codex settings

    private var savedPreviousCodex: String? {
        get { defaults.string(forKey: Self.previousCodexKey) }
        set { defaults.set(newValue, forKey: Self.previousCodexKey) }
    }

    /// Points Codex at the proxy. A problem here (a provider of its own, an
    /// unreadable file) leaves Codex as it was, with Claude Code still covered.
    private func connectCodex() {
        isGuardingCodex = false
        codexProblem = nil
        guard Self.isCodexInstalled else {
            codexProblem = "Codex isn't set up on this Mac yet. Open it once, then switch this on again."
            return
        }
        guard let text = readCodexConfig() else { return }
        let wasConnected = CodexSettings.isConnected(text)
        do {
            let next = try CodexSettings.connected(text, proxyURL: Self.proxyURL)
            guard next.text == text || writeCodexConfig(next.text) else {
                codexProblem = "Codex's settings file couldn't be saved, so it was left as it was."
                return
            }
            if !wasConnected { savedPreviousCodex = next.previous }
            noteCodexRoute(true)
            isGuardingCodex = true
            log.notice("on · Codex points at \(CodexSettings.baseURL(proxyURL: Self.proxyURL), privacy: .public)\(wasConnected ? " (already did)" : "", privacy: .public) · restart Codex and the ChatGPT app to use it")
        } catch {
            codexProblem = error.message
            log.error("Codex left as it was: \(error.message, privacy: .public)")
        }
    }

    private func restoreCodexSettings() {
        guard Self.isCodexInstalled, let text = readCodexConfig(),
              CodexSettings.isConnected(text) || text.contains(CodexSettings.blockStart) else { return }
        if writeCodexConfig(CodexSettings.disconnected(text, previous: savedPreviousCodex)) {
            savedPreviousCodex = nil
            log.notice("Codex settings restored")
        }
    }

    /// nil (and `codexProblem` set) when the file can't be read as text: never
    /// overwrite a file we can't read. No file yet: empty.
    private func readCodexConfig() -> String? {
        let url = Self.codexConfigURL
        guard FileManager.default.fileExists(atPath: url.path) else { return "" }
        guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else {
            log.error("can't read \(url.path, privacy: .public)")
            codexProblem = "Codex's settings file couldn't be read, so it was left alone."
            return nil
        }
        return text
    }

    /// Keeps a copy of the previous file next to it (`config.toml.loki-backup`).
    private func writeCodexConfig(_ text: String) -> Bool {
        let url = Self.codexConfigURL
        let fm = FileManager.default
        let existed = fm.fileExists(atPath: url.path)
        if existed {
            let backup = url.appendingPathExtension("loki-backup")
            try? fm.removeItem(at: backup)
            do { try fm.copyItem(at: url, to: backup) } catch { log.error("backup failed: \(error.localizedDescription, privacy: .public)") }
        }
        do {
            try Data(text.utf8).write(to: url, options: .atomic)
            // Codex keeps it owner-only (it can hold MCP tokens); a write keeps an existing mode.
            if !existed { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
            log.notice("saved \(url.path, privacy: .public)")
            return true
        } catch {
            log.error("couldn't save \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}
