import AppKit

struct SpellingChoice: Identifiable, Equatable {
    let word: String
    let range: NSRange
    let alternatives: [String]
    var explanation: String? = nil
    /// Set for a grammar rule fix.
    var ruleKind: String? = nil
    var id: NSRange { range }
    var category: String {
        if let ruleKind { return ruleKind == "Miscellaneous" ? "Grammar" : ruleKind }
        return explanation == nil ? "Spelling" : "Word choice"
    }
}

/// A spelling pick belongs to one occurrence in one captured editor.
@MainActor
struct SpellingSuggestions {
    let choices: [SpellingChoice]
    let target: CaretInfo
    private let fieldValue: String

    init?(for target: CaretInfo, rules: [SpellingChoice] = []) {
        guard let element = target.element, let value = AccessibilityService.shared.stringValue(of: element) else { return nil }
        self.init(target: target, fieldValue: value, rules: rules)
    }

    /// `rules`: grammar fixes, kept only inside prose and where no spelling
    /// choice already covers the text.
    init?(target: CaretInfo, fieldValue: String, rules: [SpellingChoice] = []) {
        guard !target.unsupportedWritingContent, Self.matches(target, in: fieldValue) else { return nil }
        let ranges = target.writingDraft?.spellingRanges ?? GenericTextParser.proseRanges(in: target.text)
        let spelling = Self.choices(in: target.text, editable: ranges, vocabulary: PersonalizationProfile.current?.recognitionVocabulary() ?? [])
        let source = target.text as NSString
        let extra = rules.filter { rule in
            NSMaxRange(rule.range) <= source.length && source.substring(with: rule.range) == rule.word &&
                ranges.contains { NSIntersectionRange($0, rule.range) == rule.range } &&
                !spelling.contains { NSIntersectionRange($0.range, rule.range).length > 0 }
        }
        choices = (spelling + extra).sorted { $0.range.location < $1.range.location }
        guard !choices.isEmpty else { return nil }
        self.target = target
        self.fieldValue = fieldValue
    }

    private static func matches(_ target: CaretInfo, in value: String) -> Bool {
        let range = NSRange(location: target.range.location, length: target.range.length)
        let text = value as NSString
        return range.location >= 0 && range.length > 0 && range.location <= text.length &&
            range.length <= text.length - range.location && text.substring(with: range) == target.text
    }

    static func choices(in text: String, editable: [NSRange], vocabulary: [String] = [], language: String? = nil) -> [SpellingChoice] {
        let source = text as NSString
        guard source.length <= HoverSuggestionsModel.maxAutoCheckCharacters, !editable.isEmpty else { return [] }
        let checker = NSSpellChecker.shared
        let dictionary = language ?? checker.language()
        let known = Set(vocabulary.map { $0.lowercased() })
        var choices: [SpellingChoice] = []
        var offset = 0
        while offset < source.length {
            let range = checker.checkSpelling(of: text, startingAt: offset, language: dictionary, wrap: false,
                                              inSpellDocumentWithTag: 0, wordCount: nil)
            guard range.location != NSNotFound, range.location >= offset, range.length > 0,
                  NSMaxRange(range) <= source.length else { break }
            offset = NSMaxRange(range)
            guard editable.contains(where: { NSIntersectionRange($0, range) == range }) else { continue }
            let word = source.substring(with: range)
            guard !known.contains(word.lowercased()) else { continue }
            var seen: Set<String> = [word]
            var guesses = checker.guesses(forWordRange: range, in: text, language: dictionary, inSpellDocumentWithTag: 0) ?? []
            // Title case can return only a name even when the lowercase word has no guesses.
            if guesses.isEmpty || word.first?.isUppercase == true {
                guesses += missingLetterGuesses(for: word, language: dictionary, checker: checker)
            }
            let alternatives = guesses.filter { !$0.isEmpty && !$0.contains(where: \.isNewline) && seen.insert($0).inserted }
            if !alternatives.isEmpty { choices.append(SpellingChoice(word: word, range: range, alternatives: alternatives)) }
        }
        return choices
    }

    // Load the Mac's English word list on first use. Each hit still needs to
    // pass the spelling check for the user's active dialect.
    private static let englishWords: Set<String> = {
        guard let list = try? String(contentsOfFile: "/usr/share/dict/words", encoding: .utf8) else { return [] }
        return Set(list.utf8.split(separator: 10).lazy.map { String(decoding: $0, as: UTF8.self) })
    }()

    private static func missingLetterGuesses(for word: String, language: String, checker: NSSpellChecker) -> [String] {
        let lower = word.lowercased()
        guard Locale(identifier: language).language.languageCode?.identifier == "en",
              (2...48).contains(lower.utf8.count), lower.utf8.allSatisfy({ (97...122).contains($0) }),
              word == lower || word == lower.capitalized else { return [] }
        var hits = Set<String>()
        for position in lower.indices + [lower.endIndex] {
            for letter in "abcdefghijklmnopqrstuvwxyz" {
                var candidate = lower
                candidate.insert(letter, at: position)
                if englishWords.contains(candidate) { hits.insert(candidate) }
            }
        }
        return hits.sorted().filter {
            checker.checkSpelling(of: $0, startingAt: 0, language: language, wrap: false,
                                  inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
        }.map { word == lower ? $0 : $0.capitalized }
    }

    func apply(_ choice: SpellingChoice, replacement: String) -> Bool {
        guard choices.contains(choice) else { return false }
        return Self.apply(choice, replacement: replacement, to: target, fieldValue: fieldValue)
    }

    nonisolated static func isSingleSpellingEdit(from original: String, to candidate: String) -> Bool {
        if candidate.difference(from: original).count == 1 { return true }
        guard candidate.count == original.count else { return false }
        let changed = zip(original, candidate).enumerated().filter { $0.element.0 != $0.element.1 }
        return changed.count == 2 && changed[1].offset == changed[0].offset + 1 &&
            changed[0].element.0 == changed[1].element.1 && changed[0].element.1 == changed[1].element.0
    }

    /// A shortcut can fix an unambiguous missing letter or transposition.
    /// Other dictionary alternatives stay available for an explicit click.
    static func automaticCorrections(in target: CaretInfo, language: String?, vocabulary: [String]) -> [(SpellingChoice, String)] {
        let checker = NSSpellChecker.shared
        let dictionary = checker.language()
        if let language, Locale(identifier: language).language.languageCode != Locale(identifier: dictionary).language.languageCode { return [] }
        let ranges = target.writingDraft?.spellingRanges ?? SlackTextParser.proseRanges(in: target.text)
        let options = choices(in: target.text, editable: ranges, vocabulary: vocabulary, language: dictionary)
        return options.compactMap { choice -> (SpellingChoice, String)? in
            guard choice.word.allSatisfy(\.isLowercase) else { return nil }
            let plausible = choice.alternatives.filter { candidate in
                guard candidate.allSatisfy(\.isLowercase) else { return false }
                return isSingleSpellingEdit(from: choice.word, to: candidate)
            }
            guard !plausible.isEmpty else { return nil }
            if choice.alternatives.count == 1 { return (choice, plausible[0]) }
            guard let preferred = checker.correction(forWordRange: choice.range, in: target.text,
                                                     language: dictionary, inSpellDocumentWithTag: 0),
                  plausible.contains(preferred) else { return nil }
            return (choice, preferred)
        }
    }

    static func apply(_ choice: SpellingChoice, replacement: String, to target: CaretInfo, fieldValue: String) -> Bool {
        let service = AccessibilityService.shared
        let allowed = target.writingDraft?.spellingRanges ?? GenericTextParser.proseRanges(in: target.text)
        guard matches(target, in: fieldValue), allowed.contains(where: { NSIntersectionRange($0, choice.range) == choice.range }),
              (target.text as NSString).substring(with: choice.range) == choice.word,
              choice.alternatives.contains(replacement), let element = target.element,
              let app = NSWorkspace.shared.frontmostApplication, let focused = service.focusedEditableElement(in: app),
              CFEqual(element, focused), service.stringValue(of: element) == fieldValue else { return false }
        let applied: Bool
        if WritingEditor(bundleIdentifier: app.bundleIdentifier) == .slack {
            let range = CFRange(location: target.range.location + choice.range.location, length: choice.range.length)
            applied = service.replaceSlackWord(choice.word, with: replacement, in: element, range: range, fieldValue: fieldValue)
        } else if let draft = target.writingDraft {
            guard let preview = draft.replacingSpelling(in: choice.range, with: replacement) else { return false }
            applied = service.replaceText(in: element, targetRange: target.range, replacementText: preview,
                                          isSelection: target.isSelection, expectedText: target.text, writingDraft: draft)
        } else {
            let range = CFRange(location: target.range.location + choice.range.location, length: choice.range.length)
            applied = service.replaceText(in: element, targetRange: range, replacementText: replacement,
                                          isSelection: false, expectedText: choice.word, writingDraft: nil, allowWholeFieldFallback: false)
        }
        if applied {
            HistoryStore.shared.add(originalText: choice.word, convertedText: replacement, tone: .fixAndPolish, appName: app.localizedName)
        }
        return applied
    }
}
