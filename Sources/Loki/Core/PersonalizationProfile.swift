import Foundation

/// User-maintained context shared by Writing and Voice. Read once per launch
/// so suggestions cached for an input cannot outlive a profile change.
struct PersonalizationProfile: Decodable, Sendable {
    struct ContextualReplacement: Decodable, Sendable {
        let heard: String
        let replacement: String
        let contextTerms: [String]
        let preserveTerms: [String]?
    }

    let vocabulary: [String]?
    let writing: String?
    let voice: String?
    var contextualReplacements: [ContextualReplacement]? = nil
    /// Words learned from accepted text (LearnedWords). Read live unless a test or eval supplies its own.
    var learnedWords: [String]? = nil
    private var learned: [String] { learnedWords ?? LearnedWords.current }
    var learnedMishearings: [String]? = nil
    var learnedStyle: String? = nil
    /// "heard → meant" pairs for the dictation clean-up prompt.
    var mishearingHints: [String] { learnedMishearings ?? LearnedWords.snapshotNow.mishearings }
    var styleNote: String { learnedStyle ?? LearnedWords.snapshotNow.style }

    private enum CodingKeys: String, CodingKey { case vocabulary, writing, voice, contextualReplacements }

    var protectedTerms: [String] {
        recognitionVocabulary().filter { $0.first?.isUppercase == true || $0.contains("-") }
    }

    static let current: Self? = {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        // No profile file: an empty one, so learned words still reach the prompts.
        return load(from: support.appending(path: "Loki/personalization.json"))
            ?? (MLXServerController.isRunningUnderTests ? nil : Self(vocabulary: nil, writing: nil, voice: nil))
    }()

    static func load(from url: URL) -> Self? {
        let byteLimit = 8_192
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: byteLimit + 1), data.count <= byteLimit else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func recognitionVocabulary(screenTerms: [String] = []) -> [String] {
        let personalTerms = (vocabulary ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.utf8.count <= 80 && $0.rangeOfCharacter(from: .newlines) == nil }
        var seen = Set<String>()
        // Yours first, then what Loki learned from your accepted text, then the screen.
        let terms = (personalTerms.prefix(48) + learned + screenTerms).filter { seen.insert($0.lowercased()).inserted }
        return Array(terms.prefix(100))
    }

    func confirmedCorrection(for draft: String, screenContext: String?) -> ContextualReplacement? {
        guard let screenContext else { return nil }
        return contextualReplacements?.first { rule in
            draft.caseInsensitiveCompare(rule.heard) == .orderedSame &&
            !rule.replacement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            rule.contextTerms.contains { term in
                let term = term.trimmingCharacters(in: .whitespacesAndNewlines)
                return !term.isEmpty && screenContext.localizedCaseInsensitiveContains(term)
            }
        }
    }
}
