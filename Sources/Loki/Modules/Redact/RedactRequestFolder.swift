import Foundation
import SQLite3

/// Resolves a working folder from client metadata and uses it only in the local activity table.
enum RedactRequestFolder {
    private static let claudePrefix = "Primary working directory: "

    static func resolve(in body: Data, codexState: URL) -> String? {
        guard body.range(of: Data(claudePrefix.utf8)) != nil || body.range(of: Data("\"client_metadata\"".utf8)) != nil,
              let request = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return nil }
        if let metadata = request["client_metadata"] as? [String: Any],
           let threadID = metadata["thread_id"] as? String, UUID(uuidString: threadID) != nil {
            return codexFolder(threadID: threadID, database: codexState)
        }

        // Claude Code supplies its working folder as " - Primary working directory: …" in
        // the system prompt or, in newer versions, a role "system" message. User text is
        // never read, so a pasted line can't name another folder.
        func texts(_ content: Any?) -> [String] {
            (content as? [[String: Any]])?.compactMap { block in
                block["type"] as? String == "text" ? block["text"] as? String : nil
            } ?? (content as? String).map { [$0] } ?? []
        }
        let systemMessages = (request["messages"] as? [[String: Any]] ?? []).filter { $0["role"] as? String == "system" }
        let systemText = texts(request["system"]) + systemMessages.flatMap { texts($0["content"]) }
        let folders = Set(systemText.flatMap { text in
            text.split(whereSeparator: \.isNewline).compactMap { line -> String? in
                let trimmed = line.drop { $0 == " " || $0 == "\t" }
                let content = trimmed.hasPrefix("- ") ? trimmed.dropFirst(2) : trimmed
                guard content.hasPrefix(claudePrefix) else { return nil }
                return absolutePath(String(content.dropFirst(claudePrefix.count)))
            }
        })
        return folders.count == 1 ? folders.first : nil
    }

    /// Codex supplies a thread ID. Read only that thread's local working folder.
    private static func codexFolder(threadID: String, database: URL) -> String? {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, "SELECT cwd FROM threads WHERE id = ?", -1, &statement, nil) == SQLITE_OK else { return nil }
        return threadID.lowercased().withCString { id in
            guard sqlite3_bind_text(statement, 1, id, -1, nil) == SQLITE_OK,
                  sqlite3_step(statement) == SQLITE_ROW,
                  let cwd = sqlite3_column_text(statement, 0) else { return nil }
            return absolutePath(String(cString: cwd))
        }
    }

    private static func absolutePath(_ path: String) -> String? {
        guard path.hasPrefix("/"), path.utf8.count <= 4096, !path.contains("$("),
              path.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return path
    }
}
