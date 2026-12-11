// Idiom phrase tables: fixed wrong phrases ("further adieu", "sort after") and
// their fixes, for mistakes LanguageTool's rules miss. Kept only where they
// raised no false alarm on 13,692 correct sentences. Licence: Resources/Grammar/NOTICE.
import Foundation

extension LanguageToolRules {
    /// A fixed wrong phrase (case-insensitive, whole words, longest at each
    /// spot) and its fixes, in the matched text's case.
    final class IdiomPhrases: @unchecked Sendable {
        private struct Entry { let wrong: [Character]; let fixes: [String]; let rule: Int }
        private let names: [String], messages: [String]
        private var byFirst: [String: [Entry]] = [:]   // first word, lowercased → longest first

        init(json url: URL) throws {
            struct File: Decodable {
                struct Rule: Decodable { let name: String; let message: String; let pairs: [[[String]]] }
                let rules: [Rule]
            }
            let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
            names = file.rules.map(\.name)
            messages = file.rules.map(\.message)
            for (i, rule) in file.rules.enumerated() {
                for pair in rule.pairs where pair.count == 2 {
                    for wrong in pair[0] {
                        let lower = wrong.lowercased()
                        let first = String(lower.prefix { Self.isWordChar($0) })
                        byFirst[first, default: []].append(Entry(wrong: Array(lower), fixes: pair[1], rule: i))
                    }
                }
            }
            for k in byFirst.keys { byFirst[k]!.sort { $0.wrong.count > $1.wrong.count } }
        }

        private static func isWordChar(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "'" || c == "’" }

        func matches(in text: String) -> [Match] {
            let chars = Array(text), lower = Array(text.lowercased())
            guard chars.count == lower.count else { return [] }   // lowercasing changed the length: skip, never misplace
            var out: [Match] = []
            var i = 0
            while i < chars.count {
                guard Self.isWordChar(chars[i]), i == 0 || !Self.isWordChar(chars[i - 1]) else { i += 1; continue }
                var j = i
                while j < chars.count, Self.isWordChar(lower[j]) { j += 1 }
                let found = byFirst[String(lower[i..<j])]?.first { e in
                    let end = i + e.wrong.count
                    return end <= lower.count && Array(lower[i..<end]) == e.wrong
                        && (end == lower.count || !Self.isWordChar(lower[end]) || !Self.isWordChar(e.wrong.last!))
                }
                guard let found else { i = j; continue }
                let end = i + found.wrong.count
                let matched = String(chars[i..<end])
                let start = String(chars[..<i]).utf16.count
                out.append(Match(ruleID: "IDIOM_" + names[found.rule],
                                 range: NSRange(location: start, length: matched.utf16.count),
                                 message: messages[found.rule].replacingOccurrences(of: "`", with: ""),
                                 suggestions: found.fixes.map { Self.copyCasing(from: matched, to: $0) }))
                i = end
            }
            return out
        }

        /// Each letter takes the case of the template's
        /// next letter; once the template runs out, the last case carries on.
        static func copyCasing(from template: String, to target: String) -> String {
            var cases = template.filter(\.isLetter).map(\.isUppercase).makeIterator()
            var upper = false
            return String(target.map { c -> String in
                if c.isLetter, let next = cases.next() { upper = next }
                return upper ? c.uppercased() : c.lowercased()
            }.joined())
        }
    }
}
