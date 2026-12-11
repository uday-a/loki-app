import Foundation
import LokiGrammar

/// On-device English grammar rules: LanguageTool's rule files plus Loki's
/// idiom rules, run by the native engine (LokiGrammar). Loaded on the first
/// check (about 30 ms, memory-mapped) and let go after `idleTimeout` unused,
/// so its memory is only held while you write. Checks run off the main thread.
actor GrammarRules {
    static let shared = GrammarRules()
    nonisolated static let idleTimeout: Duration = .seconds(600)

    private var checker: GrammarChecker?
    private var release: Task<Void, Never>?

    /// The bundled data folder; `LOKI_GRAMMAR_DIR` or the repo's copy for `swift run`.
    nonisolated static var dataURL: URL? {
        var candidates = [Bundle.main.resourceURL?.appendingPathComponent("Grammar"),
                          ProcessInfo.processInfo.environment["LOKI_GRAMMAR_DIR"].map(URL.init(fileURLWithPath:))]
        #if DEBUG
        candidates.append(URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../Resources/Grammar").standardizedFileURL)
        #endif
        return candidates.compactMap { $0 }.first {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent(GrammarChecker.files[0]).path)
        }
    }

    /// Rule fixes for `text`; empty when the data is missing or fails to load.
    func choices(in text: String) -> [SpellingChoice] {
        guard !text.isEmpty else { return [] }
        if checker == nil, let url = Self.dataURL { checker = try? GrammarChecker(directory: url) }
        guard let checker else { return [] }
        let issues = checker.check(text)
        release?.cancel()
        release = Task { [weak self] in
            try? await Task.sleep(for: Self.idleTimeout)
            if !Task.isCancelled { await self?.unload() }
        }
        return Self.choices(from: issues, in: text)
    }

    private func unload() { checker = nil }

    /// The rules' findings as a line for the rewrite prompt, so the model fixes
    /// them (choosing between options) along with the rest; "" when none.
    func promptHints(in text: String) -> String {
        Self.promptHints(choices(in: text), in: text)
    }

    /// Each finding with a word of context either side: “brim of water” → “brim with water”.
    nonisolated static func promptHints(_ choices: [SpellingChoice], in text: String) -> String {
        let source = text as NSString
        func widened(_ range: NSRange) -> NSRange {
            var start = range.location, end = NSMaxRange(range)
            let words = try! NSRegularExpression(pattern: #"[\w’']+"#)
            if let before = words.matches(in: text, range: NSRange(location: 0, length: start)).last { start = before.range.location }
            if let after = words.firstMatch(in: text, range: NSRange(location: end, length: source.length - end)) { end = NSMaxRange(after.range) }
            return NSRange(location: start, length: end - start)
        }
        let hints = choices.prefix(8).map { choice -> String in
            let wide = widened(choice.range)
            let head = source.substring(with: NSRange(location: wide.location, length: choice.range.location - wide.location))
            let tail = source.substring(with: NSRange(location: NSMaxRange(choice.range), length: NSMaxRange(wide) - NSMaxRange(choice.range)))
            let fixes = choice.alternatives.prefix(3).map { "“\(head)\($0)\(tail)”" }.joined(separator: " or ")
            return "“\(source.substring(with: wide))” → \(fixes)"
        }
        return hints.isEmpty ? "" : "Grammar checks found: " + hints.joined(separator: "; ") + ". Apply them where they fit the sentence, and fix anything else too.\n"
    }

    /// `text` with every fix that has exactly one replacement applied (the
    /// quick fix applies these unasked, so nothing ambiguous), in prose only:
    /// never inside code, links or other protected text.
    @MainActor static func autoFixed(_ text: String) async -> String {
        await shared.autoFixed(text, prose: GenericTextParser.proseRanges(in: text))
    }

    private func autoFixed(_ text: String, prose: [NSRange]) -> String {
        Self.applying(choices(in: text).filter { choice in
            choice.alternatives.count == 1 && prose.contains { NSIntersectionRange($0, choice.range) == choice.range }
        }, to: text)
    }

    /// Applies the first replacement of each choice, last first, skipping overlaps.
    nonisolated static func applying(_ choices: [SpellingChoice], to text: String) -> String {
        let result = NSMutableString(string: text)
        var end = Int.max
        for choice in choices.sorted(by: { $0.range.location > $1.range.location }) where NSMaxRange(choice.range) <= end {
            result.replaceCharacters(in: choice.range, with: choice.alternatives[0])
            end = choice.range.location
        }
        return result as String
    }

    /// Some messages quote a phrase that holds an already quoted suggestion:
    /// "full to the brim “with”" → “full to the brim with”.
    nonisolated static func tidy(_ message: String) -> String {
        message.replacingOccurrences(of: #"["']([^"'“”]*)“([^”]*)”([^"'“”]*)["']"#, with: "“$1$2$3”", options: .regularExpression)
    }

    /// Only fixes that replace their own range with something different.
    nonisolated static func choices(from issues: [LokiGrammar.GrammarIssue], in text: String) -> [SpellingChoice] {
        let source = text as NSString
        return issues.compactMap { issue in
            guard issue.range.location != NSNotFound, NSMaxRange(issue.range) <= source.length, issue.range.length > 0 else { return nil }
            let word = source.substring(with: issue.range)
            var seen: Set<String> = [word]
            let alternatives = issue.suggestions.filter {
                !$0.isEmpty && !$0.contains(where: \.isNewline) && seen.insert($0).inserted
            }
            guard !alternatives.isEmpty else { return nil }
            return SpellingChoice(word: word, range: issue.range, alternatives: Array(alternatives.prefix(6)),
                                  explanation: issue.message.isEmpty ? nil : tidy(issue.message), ruleKind: "Grammar")
        }
    }
}
