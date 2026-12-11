import AppKit
import Foundation

/// Correct edits prose inside a document. Whitespace, markup and literal values
/// belong to the document, even when the model reformats its reply.
enum ProofreadingFormat {
    static func isVerbatimDocument(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("#!") { return true }
        if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
            let full = NSRange(trimmed.startIndex..., in: trimmed)
            return structure.firstMatch(in: trimmed, range: full)?.range == full
        }
        guard trimmed.first == "{" || trimmed.first == "[" else { return false }
        return (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) != nil
    }

    // Match intact spans before the punctuation or whitespace inside them.
    private static let structurePattern = ([
        #"(?ms)^[ \t]{0,3}(`{3,}|~{3,})(?![`~])(?:[^\r\n]*?\1|[^\r\n]*\R.*?^[ \t]{0,3}\1[ \t]*(?=\R|\z)|.*?(?:\1|\z))"#,
        #"`+[^\r\n`]+`+"#,
        #"!?\]\((?:\\.|[^()\r\n]|\([^()\r\n]*\))*\)"#,
        #"</?[A-Za-z][\w:-]*(?:\s+(?:"[^"]*"|'[^']*'|[^'">])*)?\s*/?>"#,
        ProtectedText.urlPattern,
        #"(?i)\b(?:[a-z][a-z0-9+.-]*://|(?:[a-z0-9-]+\.)+[a-z]{2,}/)[^\s<>\x22]*[^\s<>.,!?;:'"\x22]"#,
        #"(?<!\w)(?:~/|/|[.]{1,2}/)[\w./-]+|\b[A-Za-z]:\\(?:[\w.-]+\\)*[\w.-]+|(?<!\w)--?[A-Za-z][\w-]*"#,
        #"\\[^\s]|\$\{[\w.]+\}|\{\{[^{}\n]+\}\}|&(?:#\d+|#x[\da-fA-F]+|[a-zA-Z]+);"#,
        #"(?m)^[ \t]*(?:[-*+][ \t]+\[[ xX]\]|\d+[.)]|[-*+>#•]+)[ \t]+"#,
        #"(?m)^[ \t]*(?:-[ \t]+)?[A-Za-z_][\w.-]*[ \t]*[:=](?=\s|$)"#,
        #"(?m)^[ \t]*\|?[ \t]*:?-{3,}:?[ \t]*(?:\|[ \t]*:?-{3,}:?[ \t]*)+\|?[ \t]*(?=\R|\z)"#,
        #"&&|::|->|=>|!=|==|(?=[\p{So}\p{Sk}])\X|[\p{Sm}\p{Sc}]+"#,
        #"(?m)^[ \t]+|[ \t]+(?=\R|\z)|\R|\t+| {2,}|[^\S\x20\t\r\n]+|[*_`~|\[\]{}]+"#
    ] + ProtectedText.patterns).map { "(?:\($0))" }.joined(separator: "|")
    static let structure = try! NSRegularExpression(pattern: structurePattern)
    private static let csvStructure = try! NSRegularExpression(pattern: structurePattern + #"|[",]"#)

    private static func structure(in text: String) -> NSRegularExpression {
        let lines = text.split(whereSeparator: \.isNewline)
        return lines.count > 1 && lines.allSatisfy { $0.contains(",") } ? csvStructure : structure
    }

    private static let word = try! NSRegularExpression(pattern: #"[\p{L}\p{M}\p{N}_]+(?:['’][\p{L}\p{M}]+)*"#)

    // These marks can represent native rich content when projected as text.
    // Typed @mentions, #channels and links are plain: ProtectedText keeps them
    // unchanged, and Slack's copy probe still refuses real mention/link objects.
    private static let richMarkup = try! NSRegularExpression(pattern:
        #"(?mi)^[ \t]*(?:`{3,}|~{3,}|>+[ \t]*|(?:[-*+•]|\d+[.)])[ \t]+|attachment:[ \t]+)|^(?: {4}|\t)[\w.-]+[ \t]*=|`[^`\r\n]+`|</?[A-Za-z][\w:-]*(?:[ \t][^<>\r\n]*)?>|<[@#!][^>\r\n]+>|\[[^\]\r\n]+\]\([^\r\n]+\)|\[selected:[^\]\r\n]+\]|(?<![\w*])\*{1,2}\S[^\r\n]*?\*{1,2}(?!\w)|(?<!\w)[_~]\S[^\r\n]*?[_~](?!\w)"#)

    static func isPlainWritingText(_ text: String) -> Bool {
        richMarkup.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) == nil
    }

    // A semicolon next to the apostrophe key can split a contraction. Recover
    // only a recognized form that the suggestion independently spelled out.
    private static let mistypedContraction = try! NSRegularExpression(pattern:
        #"(?i)\b(?:(?:it|that|there|here|he|she|who|what|where|how|let);s|i;m|(?:you|we|they);re|(?:i|you|we|they);ve|(?:i|you|he|she|it|we|they);(?:ll|d)|(?:don|doesn|didn|can|won|isn|aren|wasn|weren|couldn|wouldn|shouldn|hasn|haven|hadn|mustn);t)\b"#)

    static func restoringContractions(in original: String, from suggestion: String) -> String? {
        guard original.contains(";") else { return nil }
        let words = Set(suggestion.lowercased().replacingOccurrences(of: "’", with: "'")
            .split { !$0.isLetter && $0 != "'" }.map(String.init))
        let repaired = NSMutableString(string: original)
        for match in mistypedContraction.matches(in: original, range: NSRange(original.startIndex..., in: original)).reversed() {
            let corrected = repaired.substring(with: match.range).replacingOccurrences(of: ";", with: "'")
            if words.contains(corrected.lowercased()) {
                repaired.replaceCharacters(in: match.range, with: corrected)
            }
        }
        let result = repaired as String
        return result == original ? nil : result
    }

    @MainActor
    private static func spellingGuesses(for token: String, at range: NSRange, in original: String) -> [String] {
        let checker = NSSpellChecker.shared
        guard token.count >= 3, token.allSatisfy(\.isLowercase),
              checker.checkSpelling(of: token, startingAt: 0, language: "en_US", wrap: false,
                                    inSpellDocumentWithTag: 0, wordCount: nil) == NSRange(location: 0, length: token.utf16.count)
        else { return [] }
        return checker.guesses(forWordRange: range, in: original, language: "en_US", inSpellDocumentWithTag: 0) ?? []
    }

    /// Leave an ambiguous misspelling alone when a nearby spelling in the
    /// suggestion matches none of the dictionary alternatives.
    @MainActor
    static func keepingUncertainSpellings(in suggestion: String, original: String) -> String {
        guard original.utf16.count <= HoverSuggestionsModel.maxAutoCheckCharacters,
              (MLXClient.languageName(of: original) ?? "English") == "English" else { return suggestion }
        let before = original as NSString
        let after = suggestion as NSString
        let sourceWords = word.matches(in: original, range: NSRange(location: 0, length: before.length))
        let resultWords = word.matches(in: suggestion, range: NSRange(location: 0, length: after.length))
        let originalWords = Set(sourceWords.map { before.substring(with: $0.range).lowercased() })
        let proposedWords = resultWords.map { after.substring(with: $0.range).lowercased() }
        var repairs: [NSRange: [String]] = [:]
        for source in sourceWords {
            let token = before.substring(with: source.range)
            guard token.count >= 4, !proposedWords.contains(token.lowercased()) else { continue }
            let matches = proposedWords.indices.filter { index in
                let proposed = proposedWords[index]
                return !originalWords.contains(proposed) && proposed.hasPrefix(token.prefix(3)) &&
                    abs(proposed.count - token.count) <= 2 && proposed.difference(from: token).count == 2
            }
            guard matches.count == 1, let index = matches.first else { continue }
            let guesses = spellingGuesses(for: token, at: source.range, in: original)
            if guesses.count > 1, !guesses.contains(where: { $0.lowercased() == proposedWords[index] }) {
                repairs[resultWords[index].range, default: []].append(token)
            }
        }
        let output = NSMutableString(string: suggestion)
        for (range, tokens) in repairs.sorted(by: { $0.key.location > $1.key.location }) where tokens.count == 1 {
            output.replaceCharacters(in: range, with: tokens[0])
        }
        return output as String
    }

    /// Salvage a small dictionary-backed typo from a rejected rewrite without
    /// importing its other changes. The normal meaning check still runs.
    @MainActor
    static func restoringSpelling(in original: String, from suggestion: String) -> String? {
        guard original.utf16.count <= HoverSuggestionsModel.maxAutoCheckCharacters,
              (MLXClient.languageName(of: original) ?? "English") == "English" else { return nil }
        let source = original as NSString
        let full = NSRange(location: 0, length: source.length)
        let protected = structure(in: original).matches(in: original, range: full).map(\.range)
        let candidateWords = Set(suggestion.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
        let output = NSMutableString(string: original)
        for match in word.matches(in: original, range: full).reversed() {
            let range = match.range
            let token = source.substring(with: range)
            guard !candidateWords.contains(token),
                  !protected.contains(where: { NSIntersectionRange($0, range).length > 0 }) else { continue }
            let guesses = spellingGuesses(for: token, at: range, in: original)
            let agreed = guesses.filter { candidateWords.contains($0) && $0.allSatisfy(\.isLowercase) && $0.difference(from: token).count == 1 }
            if agreed.count == 1 { output.replaceCharacters(in: range, with: agreed[0]) }
        }
        let result = output as String
        return result == original ? nil : result
    }

    // Keep these boundaries in tone rewrites too. Ordinary punctuation can change.
    private static let formatting = try! NSRegularExpression(pattern:
        #"(?m)^[ \t]*(?:\d+[.)]|[-*+>#•]+)[ \t]+|^[ \t]+|[ \t]+(?=\R|\z)|\R|\t+| {2,}|(?<!\w)[*_~]+(?=\S)|(?<=\S)[*_~]+(?!\w)|</?[buise][\w:-]*>|(?<=\s)[-/]+(?=\s)|(?=[\p{So}\p{Sk}])\X"#)

    static func preservesFormatting(of original: String, in output: String) -> Bool {
        func marks(_ text: String) -> [String] {
            let plain = ProtectedText.mask(text).text
            let ns = plain as NSString
            return formatting.matches(in: plain, range: NSRange(location: 0, length: ns.length))
                .map { ns.substring(with: $0.range) }
        }
        let source = marks(original)
        return source.isEmpty || source == marks(output)
    }

    /// Supply a spelling clue to the model. It still has to decide whether the
    /// word fits the sentence and adjust the surrounding grammar.
    @MainActor
    static func spellingHints(in text: String, vocabulary: [String]) -> String {
        guard text.utf16.count <= HoverSuggestionsModel.maxAutoCheckCharacters, MLXClient.languageName(of: text) == "English" else { return "" }
        let checker = NSSpellChecker.shared
        let source = text as NSString
        let literals = structure(in: text).matches(in: text, range: NSRange(location: 0, length: source.length))
        let known = Set(vocabulary.map { $0.lowercased() })
        var cursor = 0
        var hints: [String] = []
        for _ in 0..<32 {
            guard cursor < source.length, hints.count < 8 else { break }
            let range = checker.checkSpelling(of: text, startingAt: cursor, language: "en_US", wrap: false,
                                              inSpellDocumentWithTag: 0, wordCount: nil)
            guard range.location != NSNotFound, NSMaxRange(range) > cursor else { break }
            cursor = NSMaxRange(range)
            let word = source.substring(with: range)
            guard word.count >= 3, word.allSatisfy(\.isLowercase), !known.contains(word),
                  !literals.contains(where: { NSIntersectionRange($0.range, range).length > 0 }),
                  let guesses = checker.guesses(forWordRange: range, in: text, language: "en_US", inSpellDocumentWithTag: 0),
                  let guess = guesses.first, guesses.count == 1, guess.allSatisfy(\.isLowercase) else { continue }
            hints.append("\(word) → \(guess)")
        }
        return hints.isEmpty ? "" : "Likely misspellings. Correct them where they fit the sentence and fix the surrounding grammar: " + hints.joined(separator: ", ") + "\n"
    }

    static func restoringLayout(of original: String, in corrected: String, wordEditsOnly: Bool = false) -> String? {
        guard !corrected.isEmpty else { return nil }
        if original == corrected { return original }
        let source = original as NSString
        let result = corrected as NSString
        func matches(_ regex: NSRegularExpression, _ text: NSString) -> [NSRange] {
            regex.matches(in: text as String, range: NSRange(location: 0, length: text.length)).map(\.range)
        }
        let syntax = structure(in: original)
        let layout = matches(syntax, source)
        let resultLayout = matches(syntax, result)
        guard wordEditsOnly || !layout.isEmpty || !resultLayout.isEmpty else { return corrected }

        let originalWords = matches(word, source)
        let resultWords = matches(word, result)
        // If all literal spans are still in place, use the full correction.
        // Counting words *before* each span catches moved paragraph boundaries.
        func signature(_ ranges: [NSRange], in text: NSString, words: [NSRange]) -> [(String, Int)] {
            var index = 0
            return ranges.map { range in
                while index < words.count && words[index].location < range.location { index += 1 }
                // Spaces touching markup affect its meaning, e.g. **bold**
                // and ** bold **. Include those spaces in the comparison.
                let start = range.location
                let end = NSMaxRange(range)
                let lower = start > 0 && text.character(at: start - 1) == 32 ? start - 1 : start
                let upper = end < text.length && text.character(at: end) == 32 ? end + 1 : end
                return (text.substring(with: NSRange(location: lower, length: upper - lower)), index)
            }
        }
        if !wordEditsOnly, signature(layout, in: source, words: originalWords).elementsEqual(
            signature(resultLayout, in: result, words: resultWords), by: ==) {
            return corrected
        }

        // The model reformatted the text. Transfer only aligned word edits
        // onto the original, never its punctuation, markup, or spacing.
        let old = originalWords.map { source.substring(with: $0) }
        let new = resultWords.map { result.substring(with: $0) }
        guard old.count <= 2_048, new.count <= 2_048 else { return nil }
        let diff = new.difference(from: old)
        let removed = Set(diff.removals.map { change in
            switch change { case .remove(let i, _, _), .insert(let i, _, _): i }
        })
        let inserted = Set(diff.insertions.map { change in
            switch change { case .remove(let i, _, _), .insert(let i, _, _): i }
        })
        var replacements: [(NSRange, String)] = []
        var ambiguous = false
        var i = 0, j = 0, literal = 0
        while i < old.count || j < new.count {
            let a = i, b = j
            while removed.contains(i) { i += 1 }
            while inserted.contains(j) { j += 1 }
            if i - a == j - b {
                for offset in a..<i {
                    let range = originalWords[offset]
                    while literal < layout.count && NSMaxRange(layout[literal]) <= range.location { literal += 1 }
                    if literal == layout.count || NSIntersectionRange(layout[literal], range).length == 0 {
                        replacements.append((range, new[b + offset - a]))
                    }
                }
            } else {
                // Keep this phrase intact. Independent edits on either side
                // can still be offered without guessing where it belongs.
                ambiguous = true
            }
            if i < old.count && j < new.count { i += 1; j += 1 }
        }
        guard !ambiguous || !replacements.isEmpty else { return nil }
        let repaired = NSMutableString(string: original)
        for (range, value) in replacements.reversed() { repaired.replaceCharacters(in: range, with: value) }
        return repaired as String
    }

    /// If the full reply lost a delimiter, proofread just the prose between
    /// delimiters. The caller's original suggestion deadline still applies.
    @MainActor
    static func recover(original: String, language: String?, screenContext: String?,
                        client: MLXClient = .shared, after error: Error) async throws -> String {
        let source = original as NSString
        let full = NSRange(location: 0, length: source.length)
        let literals = structure(in: original).matches(in: original, range: full)
        guard !literals.isEmpty else { throw error }

        var cursor = 0
        var pieces: [String] = []
        var incomplete = false
        for boundary in literals.map(\.range) + [NSRange(location: source.length, length: 0)] {
            try Task.checkCancellation()
            let gap = NSRange(location: cursor, length: boundary.location - cursor)
            var prose = source.substring(with: gap)
            let trimmed = prose.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.rangeOfCharacter(from: .letters) != nil, let range = prose.range(of: trimmed) {
                do {
                    var raw = ""
                    for try await token in client.streamRephrase(text: trimmed, tone: .fixAndPolish, language: language,
                                                                 screenContext: screenContext, personalization: .writing) {
                        try Task.checkCancellation()
                        raw += token
                    }
                    try Task.checkCancellation()
                    let fix = try SuggestionsViewModel.finishedWritingOutput(raw, original: trimmed, tone: .fixAndPolish)
                    if let language, MLXClient.isWrongLanguage(fix, expected: language) { throw error }
                    // A fragment beside inline markup is part of a sentence.
                    // Keep its punctuation and mid-sentence capitalization.
                    let lineStart = source.lineRange(for: NSRange(location: cursor, length: 0)).location
                    let prefix = source.substring(with: NSRange(location: lineStart, length: cursor - lineStart))
                    let inline = prefix.contains(where: \.isLetter)
                    let beforeMarkup = boundary.length > 0 && !source.substring(with: boundary).contains(where: \.isNewline)
                    var replacement = fix
                    if inline || beforeMarkup {
                        guard let words = restoringLayout(of: trimmed, in: fix, wordEditsOnly: true) else { throw error }
                        replacement = words
                    }
                    if inline, trimmed.first?.isLowercase == true, replacement.first?.isUppercase == true,
                       replacement.prefix(while: \.isLetter).dropFirst().first?.isLowercase == true,
                       let first = replacement.first {
                        replacement = first.lowercased() + replacement.dropFirst()
                    }
                    prose.replaceSubrange(range, with: replacement)
                } catch is ProtectedTextChanged {
                    incomplete = true
                } catch is WritingOutputRejected {
                    incomplete = true
                }
            }
            pieces.append(prose)
            pieces.append(source.substring(with: boundary))
            cursor = NSMaxRange(boundary)
        }
        let result = pieces.joined()
        guard !incomplete || result != original,
              SuggestionsViewModel.preservesWritingDetails(original: original, output: result, tone: .fixAndPolish)
        else { throw error }
        return result
    }
}
