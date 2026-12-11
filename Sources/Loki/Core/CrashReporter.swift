import Foundation
import Sentry

/// Crash reports through Sentry. Only builds made with a DSN (`SentryDSN`, set by
/// `build_app.sh` from `SENTRY_DSN`) send anything: local builds never do. It sends
/// crashes only (Loki's own, and the model process's crash log when that process
/// dies): no breadcrumbs, sessions, performance data or personal data, so nothing
/// the user types, dictates or copies leaves the Mac. On by default, with a switch
/// in Settings › About Loki.
@MainActor @Observable
final class CrashReporter {
    static let shared = CrashReporter()
    private static let enabledKey = "crashReports.enabled"

    /// This build has a DSN, so it can send crash reports.
    private(set) var isAvailable = false
    var isEnabled = UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true {
        didSet {
            guard isEnabled != oldValue else { return }
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            if isEnabled { start() } else { SentrySDK.close() }
        }
    }

    private init() {}

    func start() {
        guard let dsn = Bundle.main.object(forInfoDictionaryKey: "SentryDSN") as? String, !dsn.isEmpty,
              !MLXServerController.isRunningUnderTests else { return }
        isAvailable = true
        guard isEnabled, !SentrySDK.isEnabled else { return }
        SentrySDK.start { options in
            options.dsn = dsn
            // Release builds carry the update key; anything else is someone's own build.
            options.environment = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") == nil ? "local" : "production"
            options.sendDefaultPii = false
            options.enableAutoSessionTracking = false      // no usage pings
            options.maxBreadcrumbs = 0                      // no trail of what happened before
            options.enableAutoBreadcrumbTracking = false
            options.enableNetworkBreadcrumbs = false
            options.enableNetworkTracking = false
            options.enableCaptureFailedRequests = false
            options.enableAutoPerformanceTracing = false
            options.enableSwizzling = false
            options.enableDataSwizzling = false
            options.enableFileManagerSwizzling = false
            options.enableMetrics = false
            options.attachStacktrace = false            // a model-process report needs no Loki threads
            options.enableAppHangTracking = false
            options.enableUncaughtNSExceptionReporting = true   // macOS doesn't crash on these by itself
            // @Sendable: Sentry calls this off the main thread.
            options.beforeSend = { @Sendable event in
                event.user = nil
                event.serverName = nil
                Self.hideHomeFolder(in: event)
                return event
            }
        }
    }

    /// The model process ended on its own (crash, or killed by macOS). Sends one
    /// event, with macOS's crash log for that process attached when it writes one.
    func reportModelProcessExit(status: Int32) {
        guard SentrySDK.isEnabled else { return }
        let ended = Date().addingTimeInterval(-2)
        Task.detached(priority: .utility) {
            var log: URL?
            for _ in 0..<15 {      // macOS writes the .ips a moment after the crash; none for SIGKILL
                log = Self.newestCrashLog(process: "LokiModel", since: ended)
                if log != nil { break }
                try? await Task.sleep(for: .seconds(1))
            }
            SentrySDK.capture(message: "Model process ended unexpectedly (status \(status))") { scope in
                scope.setLevel(.fatal)
                scope.setTag(value: "LokiModel", key: "process")
                if let log, let text = try? String(contentsOf: log, encoding: .utf8) {
                    scope.addAttachment(Attachment(data: Data(Self.hidingHomeFolder(text).utf8), filename: log.lastPathComponent))
                }
            }
        }
    }

    /// The app's path is in every stack frame, and it holds the macOS user name
    /// when Loki runs from a home folder (Downloads, ~/Applications): show `~`.
    nonisolated static func hidingHomeFolder(_ text: String) -> String {
        text.replacingOccurrences(of: NSHomeDirectory(), with: "~")
            .replacingOccurrences(of: NSHomeDirectory().replacingOccurrences(of: "/", with: "\\/"), with: "~")   // JSON-escaped, as in .ips
    }

    nonisolated static func hideHomeFolder(in event: Event) {
        event.debugMeta?.forEach { $0.codeFile = $0.codeFile.map(hidingHomeFolder) }
        let stacks = (event.threads?.compactMap(\.stacktrace) ?? []) + (event.exceptions?.compactMap(\.stacktrace) ?? [])
        stacks.forEach { $0.frames.forEach { $0.package = $0.package.map(hidingHomeFolder) } }
    }

    /// The newest `<process>-….ips` in the user's DiagnosticReports written after `since`.
    nonisolated static func newestCrashLog(process: String, since: Date) -> URL? {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files
            .filter { $0.pathExtension == "ips" && $0.lastPathComponent.hasPrefix(process + "-") }
            .compactMap { url in (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).map { (url, $0) } }
            .filter { $0.1 >= since }
            .max { $0.1 < $1.1 }?.0
    }
}
