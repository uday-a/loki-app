import Foundation

/// Keeps links, emails, @mentions, #channels and code out of the model's
/// reach. Before a rewrite each protected span becomes a placeholder `⟦n⟧`;
/// the model never sees the original, so it can't "fix" a URL or a variable
/// name. Afterwards every placeholder must come back exactly once — otherwise
/// the rewrite is refused and nothing is pasted.
enum ProtectedText {
    struct Masked: Equatable {
        let text: String
        let spans: [String]
    }

    /// In priority order: an earlier pattern wins where spans overlap
    /// (a URL inside a code block stays part of the block).
    static let urlPattern = #"https?://(?:[^\s<>()]|\([^\s<>()]*\))*(?:\([^\s<>()]*\)|[^\s<>.,!?;:'"()\]])"#
    static let patterns: [String] = [
        #"```[\s\S]*?```"#,                                   // fenced code block
        #"`[^`\n]+`"#,                                        // inline code
        #"<(?:https?://[^\s<>|]+(?:\|[^<>\r\n]*)?|[@#!][^<>\r\n]+)>"#, // Slack links and entities
        urlPattern,
        #"[\w.+-]+@[\w-]+(?:\.[\w-]+)+"#,                     // email
        #"(?<![\w@#/])@\p{Lu}[\p{L}\p{M}'’.-]+(?:[ \u00A0]+\p{Lu}[\p{L}\p{M}'’-]+)+"#, // displayed name
        #"(?<![\w@#/])[@#][A-Za-z0-9_](?:[\w.-]*[\w])?"#,     // @mention / #channel
        #"\b[A-Za-z][A-Za-z0-9]*_\w*[A-Za-z0-9]\b"#,          // snake_case identifier (system_deleted)
        #"\b[a-z]+[A-Z][A-Za-z0-9]*\b"#,                      // camelCase identifier (fetchUser)
    ]

    static func placeholder(_ index: Int) -> String { "⟦\(index)⟧" }

    static func mask(_ text: String, literalTerms: [String] = [], preserveNumbers: Bool = false) -> Masked {
        let ns = text as NSString
        var patterns = Self.patterns
        if !literalTerms.isEmpty {
            let alternatives = literalTerms.sorted { $0.count > $1.count }
                .map(NSRegularExpression.escapedPattern(for:))
                .joined(separator: "|")
            patterns.append("(?<!\\w)(?:\(alternatives))(?!\\w)")
        }
        if preserveNumbers {
            // Keep the written form of counts, times, dates and amounts.
            patterns.append(#"(?<![\p{L}\p{N}_])(?:[0-9]+(?i:st|nd|rd|th)|[$€£¥]?[−-]?\p{Nd}+(?:[.,:/–-]\p{Nd}+)*%?)(?![\p{L}\p{N}_])"#)
        }
        var taken: [NSRange] = []
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            where !taken.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                taken.append(match.range)
            }
        }
        guard !taken.isEmpty else { return Masked(text: text, spans: []) }
        taken.sort { $0.location < $1.location }
        var out = "", spans: [String] = [], cursor = 0
        for range in taken {
            out += ns.substring(with: NSRange(location: cursor, length: range.location - cursor))
            spans.append(ns.substring(with: range))
            out += placeholder(spans.count)
            cursor = range.location + range.length
        }
        out += ns.substring(from: cursor)
        return Masked(text: out, spans: spans)
    }

    private static let placeholderRegex = try! NSRegularExpression(pattern: #"⟦\s*(\d+)\s*⟧"#)

    /// Links, mentions or code that open the text ("@sarah can u look …"), split
    /// from the prose after them. The small model dropped a leading ⟦n⟧ and
    /// returned nothing for a text made only of them, so they never reach it.
    /// nil when the text does not start with one.
    static func leadingProtected(in text: String) -> (prefix: String, core: String)? {
        let masked = mask(text)
        guard !masked.spans.isEmpty,
              let range = masked.text.range(of: #"^(?:\s*⟦\d+⟧[\s,:;]*)+"#, options: .regularExpression),
              let prefix = replacePlaceholders(in: String(masked.text[range]), spans: masked.spans, lookup: {
                  $0 >= 1 && $0 <= masked.spans.count ? masked.spans[$0 - 1] : nil
              }),
              text.hasPrefix(prefix) else { return nil }
        return (prefix, String(text.dropFirst(prefix.count)))
    }

    /// Puts the originals back. nil when any placeholder is missing, repeated,
    /// unknown or left half-written — the model changed protected text.
    static func unmask(_ output: String, spans: [String]) -> String? {
        guard !spans.isEmpty else { return output }
        var seen = Set<Int>()
        let restored = replacePlaceholders(in: output, spans: spans) { index in
            guard index >= 1, index <= spans.count, seen.insert(index).inserted else { return nil }
            return spans[index - 1]
        }
        guard let restored, seen.count == spans.count,
              !restored.contains("⟦"), !restored.contains("⟧") || spans.contains(where: { $0.contains("⟧") })
        else { return nil }
        return restored
    }

    /// Match whole tokens so a longer URL or mention cannot satisfy a shorter one.
    static func preserves(original: String, result: String) -> Bool {
        mask(original).spans.sorted() == mask(result).spans.sorted()
    }

    /// Replaces each complete placeholder via `lookup`; nil from lookup aborts.
    private static func replacePlaceholders(in text: String, spans: [String], lookup: (Int) -> String?) -> String? {
        let ns = text as NSString
        var out = "", cursor = 0
        for match in placeholderRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let index = Int(ns.substring(with: match.range(at: 1))), let span = lookup(index) else { return nil }
            out += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)) + span
            cursor = match.range.location + match.range.length
        }
        return out + ns.substring(from: cursor)
    }

    /// Restores placeholders while text streams in, so the card shows the real
    /// link or code (never `⟦1⟧`). A trailing half-written placeholder is held
    /// back until it completes; the emitted prefix never changes.
    struct StreamRestorer {
        let original: String
        let spans: [String]
        private var raw = ""
        private var emittedCount = 0

        init(original: String, spans: [String]) {
            self.original = original
            self.spans = spans
        }

        /// The new text to show for this token.
        mutating func append(_ token: String) -> String {
            raw += token
            guard !spans.isEmpty else { return token }
            var stable = raw
            if let open = raw.range(of: "⟦", options: .backwards), !raw[open.lowerBound...].contains("⟧") {
                stable = String(raw[..<open.lowerBound])          // hold back "⟦1" until "⟧" arrives
            }
            let restored = ProtectedText.replacePlaceholders(in: stable, spans: spans) { index in
                (1...spans.count).contains(index) ? spans[index - 1] : ProtectedText.placeholder(index)
            } ?? stable
            let sc = restored.unicodeScalars
            guard sc.count > emittedCount else { return "" }
            let delta = String(sc.dropFirst(emittedCount))
            emittedCount = sc.count
            return delta
        }

        /// The remaining text, or nil when protected text didn't survive.
        mutating func finish() -> String? {
            guard let final = ProtectedText.unmask(raw, spans: spans),
                  ProtectedText.preserves(original: original, result: final) else { return nil }
            let sc = final.unicodeScalars
            let tail = String(sc.dropFirst(emittedCount))
            emittedCount = sc.count
            return tail
        }
    }
}

/// A rewrite that would have changed or dropped a link, mention or code.
public struct ProtectedTextChanged: LocalizedError {
    public var errorDescription: String? {
        "Couldn't keep a link, mention or code unchanged, so nothing was changed."
    }
}
