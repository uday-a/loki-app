import Foundation

/// `~/.codex/config.toml` edits that point Codex at the proxy and back. Codex in
/// Terminal and in the ChatGPT app read the same file, so one edit covers both.
/// Text edits, not a TOML parse: the file holds the user's own tables, which must
/// come back byte for byte. Pure transforms; `RedactService` reads and writes.
enum CodexSettings {
    static let providerId = "loki"
    static let blockStart = "# >>> Loki Redact · managed, removed when Redact is off >>>"
    static let blockEnd = "# <<< Loki Redact <<<"
    static let lineMark = "# Loki Redact"
    /// What a signed-in Codex talks to, and what one with an API key talks to.
    static let chatGPTUpstream = URL(string: "https://chatgpt.com/backend-api/codex")!
    static let apiKeyUpstream = URL(string: "https://api.openai.com/v1")!

    enum Problem: Error, Equatable {
        /// `model_provider` names a provider of the user's own (a gateway, Azure).
        case ownProvider(String)
        /// The active profile sets `model_provider`, which would win over ours.
        case profileProvider(String)
        /// A `model_providers.loki` Loki didn't write.
        case foreignTable
        case unsupportedConfiguration

        var message: String {
            switch self {
            case .ownProvider(let id): "Codex uses its own model provider (\(id)), so it was left as it was."
            case .profileProvider(let name): "Codex's active profile (\(name)) picks its own model provider, so it was left as it was."
            case .foreignTable: "Codex already has a provider named loki that Loki didn't add, so it was left as it was."
            case .unsupportedConfiguration: "Codex's routing settings couldn't be safely read, so they were left as they were."
            }
        }
    }

    /// Codex appends `/responses` and `/models` to this; the proxy strips the prefix.
    static func baseURL(proxyURL: String) -> String { proxyURL + RedactProxy.codexPrefix }

    /// The provider table Loki appends. Last in the file, so no key of the user's
    /// falls into it. WebSockets off: the proxy speaks plain HTTP, and Codex would
    /// otherwise try to upgrade five times per turn before falling back.
    static func block(proxyURL: String) -> [String] {
        [blockStart,
         "[model_providers.\(providerId)]",
         "name = \"OpenAI via Loki\"",
         "base_url = \"\(baseURL(proxyURL: proxyURL))\"",
         "wire_api = \"responses\"",
         "requires_openai_auth = true",
         "supports_websockets = false",
         blockEnd]
    }

    /// The file routed through `proxyURL`, plus the user's own `model_provider` line
    /// (nil = none, or already ours: the caller remembers the earlier one). The key
    /// stays where it was, before the first table; with none it goes first.
    static func connected(_ text: String, proxyURL: String) throws(Problem) -> (text: String, previous: String?) {
        var lines = text.components(separatedBy: "\n")
        try validateRouting(lines)
        if hasForeignTable(lines) { throw .foreignTable }
        if let profile = topLevel("profile", in: lines)?.value, profileProvider(profile, in: lines) != nil {
            throw .profileProvider(profile)
        }
        let ours = "model_provider = \"\(providerId)\"   \(lineMark)"
        var previous: String?
        if let current = topLevel("model_provider", in: lines) {
            switch current.value {
            case providerId: break
            case "openai":
                previous = lines[current.line]
                lines[current.line] = ours
            default: throw .ownProvider(current.value)
            }
        } else {
            lines.insert(ours, at: 0)
        }
        lines = removingBlock(lines)
        while lines.last == "" { lines.removeLast() }
        lines += [""] + block(proxyURL: proxyURL) + [""]
        try validateRouting(lines)
        guard topLevel("model_provider", in: lines)?.value == providerId else { throw .unsupportedConfiguration }
        return (lines.joined(separator: "\n"), previous)
    }

    /// Undoes `connected`, putting the user's own line back as it was. Leaves
    /// `model_provider` alone if someone has since pointed Codex elsewhere; the table
    /// goes either way (it is inert without the key).
    static func disconnected(_ text: String, previous: String?) -> String {
        var lines = removingBlock(text.components(separatedBy: "\n"))
        if let current = topLevel("model_provider", in: lines), current.value == providerId {
            if let previous {
                lines[current.line] = previous + (lines[current.line].hasSuffix("\r") && !previous.hasSuffix("\r") ? "\r" : "")
            } else {
                lines.remove(at: current.line)
            }
        }
        return lines.joined(separator: "\n")
    }

    static func isConnected(_ text: String) -> Bool {
        let lines = text.components(separatedBy: "\n")
        return topLevel("model_provider", in: lines)?.value == providerId && blockRange(lines) != nil
    }

    /// A gateway the user set as `openai_base_url` (Codex sends both sign-ins there).
    static func gateway(_ text: String) -> URL? {
        guard let value = topLevel("openai_base_url", in: text.components(separatedBy: "\n"))?.value,
              let url = URL(string: value), url.scheme != nil, url.host != nil else { return nil }
        return url
    }

    /// Where one Codex request goes: the gateway, else OpenAI's endpoint for how this
    /// request is signed in. An API key (`sk-…`) goes to the API, a ChatGPT sign-in
    /// to ChatGPT's. Per request, so signing in another way needs no restart of Loki.
    static func upstream(gateway: URL?, authorization: String?) -> URL {
        if let gateway { return gateway }
        return authorization?.hasPrefix("Bearer sk-") == true ? apiKeyUpstream : chatGPTUpstream
    }

    // MARK: - Lines

    private static func isMarker(_ line: String, _ marker: String) -> Bool {
        line == marker || line == marker + "\r"
    }

    /// Read routing syntax while preserving the user's original lines. Quoting
    /// and escapes change spelling, not the identity of a key or provider.
    private static func quoted(_ input: Substring) -> (value: String, rest: Substring)? {
        var text = input
        guard let quote = text.first, quote == "\"" || quote == "'" else { return nil }
        text.removeFirst()
        guard !text.hasPrefix(String(repeating: String(quote), count: 2)) else { return nil }
        var value = ""
        while let character = text.popFirst() {
            if character == quote { return (value, text) }
            if character == "\\", quote == "\"" {
                guard let escape = text.popFirst() else { return nil }
                switch escape {
                case "\"", "\\": value.append(escape)
                case "b": value.append("\u{08}")
                case "t": value.append("\t")
                case "n": value.append("\n")
                case "f": value.append("\u{0C}")
                case "r": value.append("\r")
                case "u", "U":
                    let count = escape == "u" ? 4 : 8
                    let digits = text.prefix(count)
                    guard digits.count == count, let code = UInt32(digits, radix: 16),
                          let scalar = Unicode.Scalar(code) else { return nil }
                    value.unicodeScalars.append(scalar)
                    text.removeFirst(count)
                default: return nil
                }
            } else {
                value.append(character)
            }
        }
        return nil
    }

    private static func path(_ input: Substring) -> (keys: [String], rest: Substring)? {
        var text = input.drop(while: { $0.isWhitespace })
        var keys: [String] = []
        while !text.isEmpty {
            if text.first == "\"" || text.first == "'" {
                guard let key = quoted(text) else { return nil }
                keys.append(key.value)
                text = key.rest
            } else {
                let key = text.prefix(while: { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") })
                guard !key.isEmpty else { return nil }
                keys.append(String(key))
                text = text.dropFirst(key.count)
            }
            text = text.drop(while: { $0.isWhitespace })
            guard text.first == "." else { return (keys, text) }
            text = text.dropFirst().drop(while: { $0.isWhitespace })
        }
        return nil
    }

    private static func table(_ line: String) -> [String]? {
        let text = line.drop(while: { $0.isWhitespace })
        guard text.first == "[" else { return nil }
        let array = text.hasPrefix("[[")
        guard let parsed = path(text.dropFirst(array ? 2 : 1)), parsed.rest.hasPrefix(array ? "]]" : "]") else { return nil }
        let tail = parsed.rest.dropFirst(array ? 2 : 1).drop(while: { $0.isWhitespace })
        return tail.isEmpty || tail.first == "#" ? parsed.keys : nil
    }

    private static func assignment(_ line: String) -> (keys: [String], value: Substring)? {
        guard let parsed = path(Substring(line)), parsed.rest.first == "=" else { return nil }
        return (parsed.keys, parsed.rest.dropFirst().drop(while: { $0.isWhitespace }))
    }

    private static func stringValue(_ text: Substring) -> String? {
        guard let parsed = quoted(text) else { return nil }
        let tail = parsed.rest.drop(while: { $0.isWhitespace })
        return tail.isEmpty || tail.first == "#" ? parsed.value : nil
    }

    /// Lines inside a multi-line string (`"""` or `\'\'\'`): a `[` there starts no table.
    private static func inStrings(_ lines: [String]) -> Set<Int> {
        var delimiter: String?
        var out: Set<Int> = []
        for (index, line) in lines.enumerated() {
            if delimiter != nil { out.insert(index) }
            var text = Substring(line)
            while !text.isEmpty {
                if let closing = delimiter {
                    if closing == "\"\"\"", text.first == "\\" {
                        text = text.dropFirst(min(2, text.count))
                    } else if text.hasPrefix(closing) {
                        text = text.dropFirst(3)
                        // Four or five closing quotes include one or two literal quotes.
                        for _ in 0..<2 where text.first == closing.first { text = text.dropFirst() }
                        delimiter = nil
                    } else {
                        text = text.dropFirst()
                    }
                } else if text.first == "#" {
                    break
                } else if text.hasPrefix("\"\"\"") || text.hasPrefix("'''") {
                    delimiter = String(text.prefix(3))
                    text = text.dropFirst(3)
                } else if text.first == "\"" || text.first == "'" {
                    guard let literal = quoted(text) else { break }
                    text = literal.rest
                } else {
                    text = text.dropFirst()
                }
            }
        }
        return out
    }

    private static func isHeader(_ lines: [String], _ index: Int, _ strings: Set<Int>) -> Bool {
        !strings.contains(index) && table(lines[index]) != nil
    }

    /// Refuse ambiguous routing instead of inserting duplicate or unusable keys.
    private static func validateRouting(_ lines: [String]) throws(Problem) {
        let strings = inStrings(lines)
        var rootKeys: Set<String> = []
        for (index, line) in lines.enumerated() where !strings.contains(index) {
            if table(line) != nil { break }
            guard let item = assignment(line), item.keys.count == 1,
                  let key = item.keys.first, ["model_provider", "profile", "openai_base_url"].contains(key) else { continue }
            guard rootKeys.insert(key).inserted, stringValue(item.value) != nil else { throw .unsupportedConfiguration }
        }
    }

    /// `key = "value"` among the lines before the first table header.
    private static func topLevel(_ key: String, in lines: [String]) -> (value: String, line: Int)? {
        let strings = inStrings(lines)
        for (index, line) in lines.enumerated() where !strings.contains(index) {
            if table(line) != nil { return nil }
            if let item = assignment(line), item.keys == [key], let value = stringValue(item.value) { return (value, index) }
        }
        return nil
    }

    /// `model_provider` inside `[profiles.<name>]`, if the profile sets one.
    private static func profileProvider(_ name: String, in lines: [String]) -> String? {
        let strings = inStrings(lines)
        var current: [String] = []
        for (index, line) in lines.enumerated() where !strings.contains(index) {
            if let header = table(line) { current = header }
            guard let item = assignment(line) else { continue }
            let full = current + item.keys
            if full == ["profiles", name, "model_provider"] { return stringValue(item.value) ?? "" }
            // Inline profiles cannot be safely edited with line transforms.
            if full == ["profiles"] || full == ["profiles", name] { return "" }
        }
        return nil
    }

    /// Loki's block: the start mark, its own table, and that table's keys, up to the
    /// end mark or the next table. Not to the end mark alone: when Codex saves the file
    /// itself (trusting a folder) its TOML writer moves a trailing comment after the
    /// tables it appends, and those tables are the user's.
    private static func blockRange(_ lines: [String]) -> ClosedRange<Int>? {
        let strings = inStrings(lines)
        guard let start = lines.indices.first(where: { !strings.contains($0) && isMarker(lines[$0], blockStart) }) else { return nil }
        var end = lines.count - 1
        if let next = lines.indices.first(where: { $0 >= start + 2 && isHeader(lines, $0, strings) }) {
            end = next - 1
        }
        if let mark = lines.indices.first(where: { $0 >= start && !strings.contains($0) && isMarker(lines[$0], blockEnd) }), mark <= end { end = mark }
        while end > start, lines[end].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { end -= 1 }
        return start...end
    }

    private static func hasForeignTable(_ lines: [String]) -> Bool {
        let ours = blockRange(lines)
        let strings = inStrings(lines)
        var current: [String] = []
        for index in lines.indices where !strings.contains(index) {
            if let header = table(lines[index]) {
                current = header
                if !(ours?.contains(index) ?? false), current.starts(with: ["model_providers", providerId]) { return true }
            }
            guard !(ours?.contains(index) ?? false) else { continue }
            if let item = assignment(lines[index]) {
                let full = current + item.keys
                if full.starts(with: ["model_providers", providerId]) || full == ["model_providers"] { return true }
            }
        }
        return false
    }

    /// The lines without Loki's block, the blank line put before it, and an end mark
    /// that drifted away from it.
    private static func removingBlock(_ lines: [String]) -> [String] {
        guard let range = blockRange(lines) else { return lines }
        var out = lines
        out.removeSubrange(range)
        if range.lowerBound > 0, out[range.lowerBound - 1].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.remove(at: range.lowerBound - 1) }
        let strings = inStrings(out)
        out = out.enumerated().filter { strings.contains($0.offset) || !isMarker($0.element, blockEnd) }.map(\.element)
        return out
    }
}
