import CryptoKit
import Foundation
import os

/// The files behind the references: `~/.loki/secrets/NAME-hash`, one per secret,
/// `0o600` in a `0o700` backup-excluded folder. A path with no spaces, so
/// `$(cat /Users/you/.loki/secrets/X_API_KEY-3f9a1c2b4d5e)` works unquoted in any
/// shell command Claude Code writes. Thread-safe: the proxy calls it per request.
final class SecretVault: @unchecked Sendable {
    struct Entry: Identifiable, Equatable {
        let id: String          // file name
        let type: String
        let masked: String
        let reference: String
        let added: Date
        let lastSeen: Date?
        let lastSeenFolder: String?
        let requests: Int       // requests it was hidden from
        /// Where it was first caught. nil for secrets saved before this was recorded.
        let firstSeen: Date?
        let firstFolder: String?
        let firstTool: String?
        /// Requests per tool ("Claude Code", "Codex CLI", "ChatGPT app"), most first.
        let tools: [(name: String, requests: Int)]

        static func == (lhs: Entry, rhs: Entry) -> Bool {
            lhs.id == rhs.id && lhs.lastSeen == rhs.lastSeen && lhs.requests == rhs.requests && lhs.lastSeenFolder == rhs.lastSeenFolder
        }
    }

    /// Per secret file: how often it turned up. In `.seen.json` next to the
    /// files (dot name, so `init` never reads it as a secret).
    struct Seen: Codable, Equatable {
        var last: Date
        var requests: Int
        var folder: String?
        var first: Date?
        var firstFolder: String?
        var firstTool: String?
        var tools: [String: Int]?
    }

    private struct Stored {
        let secret: SecretRedactor.Known
        let file: String
    }

    let directory: URL
    private let lock = NSLock()
    private var byValue: [String: Stored] = [:]
    private var seen: [String: Seen] = [:]
    private var seenURL: URL { directory.appendingPathComponent(".seen.json") }
    let referencePrefix: Data
    private let log = Logger(subsystem: "com.uday.loki", category: "redact")

    init(directory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".loki/secrets", isDirectory: true)) {
        self.directory = directory
        referencePrefix = Data("$(cat \(directory.path)/".utf8)
        let fm = FileManager.default
        for file in (try? fm.contentsOfDirectory(atPath: directory.path)) ?? [] where !file.hasPrefix(".") {
            guard let value = try? String(contentsOf: directory.appendingPathComponent(file), encoding: .utf8), !value.isEmpty else { continue }
            byValue[value] = stored(value: value, file: file)
        }
        seen = (try? Data(contentsOf: seenURL)).flatMap { try? JSONDecoder().decode([String: Seen].self, from: $0) } ?? [:]
    }

    /// After a request is redacted: every secret whose reference is in the
    /// outgoing body counts once for that request, however often it repeats.
    @discardableResult
    func noteSeen(in body: Data, at date: Date = Date(), folder: String? = nil, tool: String? = nil) -> Bool {
        lock.withLock {
            var changed = false
            for stored in byValue.values where body.range(of: Data(stored.secret.reference.utf8)) != nil {
                var activity = seen[stored.file]
                    ?? Seen(last: date, requests: 0, folder: folder, first: date, firstFolder: folder, firstTool: tool)
                activity.requests += 1
                if let tool { activity.tools = (activity.tools ?? [:]).merging([tool: 1], uniquingKeysWith: +) }
                if date >= activity.last {
                    activity.last = date
                    activity.folder = folder
                }
                seen[stored.file] = activity
                changed = true
            }
            if changed { saveSeen() }
            return changed
        }
    }

    /// Longest first, for `SecretRedactor.redact`.
    var known: [SecretRedactor.Known] {
        lock.withLock { byValue.values.map(\.secret) }.sorted { $0.value.count > $1.value.count }
    }

    /// The reference for `value`, saving it on first sight. A value seen before
    /// keeps its first reference, so every request rewrites it the same way.
    func reference(for value: String, type: String) -> String {
        lock.withLock {
            if let existing = byValue[value] { return existing.secret.reference }
            if byValue.isEmpty { createDirectory() }   // first secret: no folder for people who never use Redact
            let file = "\(SecretRedactor.typeName(type))-\(Self.hash(value))"
            if FileManager.default.createFile(atPath: directory.appendingPathComponent(file).path,
                                              contents: Data(value.utf8), attributes: [.posixPermissions: 0o600]) {
                log.notice("new secret saved as \(file, privacy: .public)")
            } else {   // the reference would point at nothing: commands reading it fail
                log.error("couldn't write \(file, privacy: .public) in \(self.directory.path, privacy: .public)")
            }
            let entry = stored(value: value, file: file)
            byValue[value] = entry
            return entry.secret.reference
        }
    }

    func entries() -> [Entry] {
        let (values, seen) = lock.withLock { (Array(byValue.values), self.seen) }
        return values
            .map { stored in
                let path = directory.appendingPathComponent(stored.file).path
                let added = (try? FileManager.default.attributesOfItem(atPath: path))?[.creationDate] as? Date
                return Entry(id: stored.file, type: stored.secret.type, masked: Self.mask(stored.secret.value),
                             reference: stored.secret.reference, added: added ?? .distantPast,
                             lastSeen: seen[stored.file]?.last, lastSeenFolder: seen[stored.file]?.folder,
                             requests: seen[stored.file]?.requests ?? 0,
                             firstSeen: seen[stored.file]?.first, firstFolder: seen[stored.file]?.firstFolder,
                             firstTool: seen[stored.file]?.firstTool,
                             tools: (seen[stored.file]?.tools ?? [:]).map { ($0.key, $0.value) }.sorted { $0.1 > $1.1 })
            }
            .sorted { lhs, rhs in
                if lhs.lastSeen != rhs.lastSeen {
                    return (lhs.lastSeen ?? .distantPast) > (rhs.lastSeen ?? .distantPast)
                }
                return lhs.added > rhs.added
            }
    }

    func remove(_ id: String) {
        lock.withLock {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(id))
            byValue = byValue.filter { $0.value.file != id }
            seen[id] = nil
            saveSeen()
        }
    }

    func removeAll() {
        lock.withLock {
            for stored in byValue.values { try? FileManager.default.removeItem(at: directory.appendingPathComponent(stored.file)) }
            byValue.removeAll()
            seen.removeAll()
            try? FileManager.default.removeItem(at: seenURL)
        }
    }

    private func saveSeen() {
        guard let data = try? JSONEncoder().encode(seen) else { return }
        FileManager.default.createFile(atPath: seenURL.path, contents: data, attributes: [.posixPermissions: 0o600])
    }

    private func createDirectory() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var url = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    private func stored(value: String, file: String) -> Stored {
        let type = file.split(separator: "-").dropLast().joined(separator: "-")
        let secret = SecretRedactor.Known(value: value, type: type.isEmpty ? "SECRET" : type,
                                          reference: "$(cat \(directory.appendingPathComponent(file).path))")
        return Stored(secret: secret, file: file)
    }

    static func hash(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// `sk-a…9f`: enough to recognise it, never enough to use it.
    static func mask(_ value: String) -> String {
        let flat = value.replacingOccurrences(of: "\n", with: " ")
        return flat.count >= 12 ? "\(flat.prefix(4))…\(flat.suffix(2))" : "••••"
    }
}
