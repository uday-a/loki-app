import Foundation

/// Opt-in private record of what Loki did with your text: each dictation (what
/// was heard, what was inserted), each rewrite you applied, and rewrites that
/// failed. Unlike the rest of Loki's learning this stores the text itself, so it
/// is off until you turn it on (Voice page). One JSON object per line in
/// Application Support/Loki/activity.jsonl, owner-only, kept out of backups,
/// trimmed to its newest half past `maxBytes`.
enum ActivityLog {
    struct Entry: Codable, Sendable {
        var date = Date()
        /// "dictation", "dictationEmpty", "rewrite", "rewriteFailed"
        var kind: String
        var app: String? = nil
        var tone: String? = nil
        var model: String? = nil
        var before: String? = nil
        var after: String? = nil
        var ms: Int? = nil
        var note: String? = nil
    }

    static let enabledKey = "activityLog.enabled"
    static let maxBytes = 3_000_000

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    /// Nil under tests, so they never touch your real log.
    static let url: URL? = {
        guard !MLXServerController.isRunningUnderTests else { return nil }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appending(path: "Loki/activity.jsonl")
    }()

    private static let queue = DispatchQueue(label: "com.uday.loki.activity-log", qos: .utility)

    static func record(_ entry: Entry) {
        guard isEnabled, let url else { return }
        queue.async { append(entry, to: url) }
    }

    /// Entries and bytes on disk, for the Voice page.
    static func stats() -> (entries: Int, bytes: Int) {
        guard let url else { return (0, 0) }
        return queue.sync {
            guard let data = try? Data(contentsOf: url) else { return (0, 0) }
            return (data.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }, data.count)
        }
    }

    static func clear() {
        guard let url else { return }
        queue.sync { try? FileManager.default.removeItem(at: url) }
    }

    static func append(_ entry: Entry, to url: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard var line = try? encoder.encode(entry) else { return }
        line.append(0x0A)
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
            fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
            var file = url
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? file.setResourceValues(values)
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd() else { return }
        try? handle.write(contentsOf: line)
        if end > UInt64(maxBytes) { trim(url) }
    }

    /// Keeps the newest half of the lines.
    private static func trim(_ url: URL) {
        guard let data = try? Data(contentsOf: url) else { return }
        let lines = data.split(separator: 0x0A)
        var kept = Data(lines.suffix(lines.count / 2).joined(separator: [0x0A]))
        kept.append(0x0A)
        try? kept.write(to: url, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        var file = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? file.setResourceValues(values)
    }
}
