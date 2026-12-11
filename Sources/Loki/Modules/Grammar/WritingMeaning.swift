import Foundation

enum WritingMeaning {
    /// The judge still reads both passages in order. These lists surface a missing
    /// detail even when several unrelated spelling corrections surround it.
    struct Comparison {
        let original: String
        let rewrite: String
        let spellingHint: String
        let originalOnlyWords: [String]
        let rewriteOnlyWords: [String]
        private let pairs: [String]
        private let removed: [String]
        private let added: [String]
        enum Review { case passage, copyEdit, paraphrase, substitutions, translation, condition }
        let review: Review
        private let question: String?

        init(original: String, rewrite: String, spellingHint: String) {
            self.original = original
            self.rewrite = rewrite
            self.spellingHint = spellingHint
            let before = Self.words(in: original)
            let after = Self.words(in: rewrite)
            originalOnlyWords = Self.unmatched(before, against: after)
            rewriteOnlyWords = Self.unmatched(after, against: before)
            // For an extensive paraphrase, lexical mismatches are poor evidence of
            // a missing fact. Let the judge compare the complete passages instead.
            guard originalOnlyWords.count + rewriteOnlyWords.count <= 12 else {
                added = []
                removed = []
                pairs = []
                review = .passage
                question = nil
                return
            }
            var remaining = rewriteOnlyWords
            var unmatched: [String] = []
            var spellings: [String] = []
            // Spelling proximity is a clue, never a verdict. Both complete
            // passages and the original difference lists stay visible to the judge.
            for word in originalOnlyWords {
                if let index = remaining.firstIndex(where: { Self.couldBeSpelling(word, $0) }) {
                    spellings.append("\(word) → \(remaining.remove(at: index))")
                } else {
                    unmatched.append(word)
                }
            }
            added = remaining
            removed = unmatched
            pairs = spellings
            let source = Set(before)
            let result = Set(after)
            let exclusivity: Set<String> = ["only", "solely", "exclusive", "exclusively"]
            let changedLimit = source.isDisjoint(with: exclusivity) != result.isDisjoint(with: exclusivity)
            let lostUncertainty = !source.isDisjoint(with: WritingMeaning.uncertainty) && result.isDisjoint(with: WritingMeaning.possibleWording)
            if !source.isEmpty && source.isDisjoint(with: result) && !result.isEmpty,
               let left = MLXClient.languageName(of: original), let right = MLXClient.languageName(of: rewrite), left != right {
                review = .translation
                question = nil
            } else if WritingMeaning.normalizingException(in: original, matching: rewrite) != original ||
                        WritingMeaning.normalizingException(in: rewrite, matching: original) != rewrite {
                review = .condition
                question = nil
            } else if changedLimit || lostUncertainty || !spellings.isEmpty {
                review = .copyEdit
                question = nil
            } else if originalOnlyWords.isEmpty, rewriteOnlyWords.isEmpty,
                      let left = Self.scope(in: before), let right = Self.scope(in: after), left != right {
                review = .paraphrase
                question = "The position of the restriction may have changed. In \"\(left)\" and \"\(right)\", is it the same person, action or thing that is exclusive?"
            } else if !source.isDisjoint(with: exclusivity) && result.contains("exclusive") ||
                        !result.isDisjoint(with: exclusivity) && source.contains("exclusive") {
                review = .substitutions
                question = nil
            } else if before.count == after.count, !originalOnlyWords.isEmpty,
                      zip(before, after).lazy.filter({ $0 != $1 }).count == originalOnlyWords.count {
                // Each changed word replaces another in position. Moved words
                // still need the comparison of the roles in both full sentences.
                review = .substitutions
                question = nil
            } else {
                review = !originalOnlyWords.isEmpty && !rewriteOnlyWords.isEmpty ? .paraphrase : .passage
                question = nil
            }
        }

        /// Keep user-provided passages on their own lines, even for multiline drafts.
        func prompt() throws -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            func singleLine(_ value: String) throws -> String {
                let literal = String(decoding: try encoder.encode(value), as: UTF8.self)
                return String(literal.dropFirst().dropLast())
            }
            if review == .substitutions || review == .translation || review == .condition {
                var lines = try ["Original: " + singleLine(original), "Rewrite: " + singleLine(rewrite)]
                if !spellingHint.isEmpty { lines.append("Spelling hint: " + (try singleLine(spellingHint))) }
                if review == .condition {
                    let first = try singleLine(Self.mainClause(in: original))
                    let second = try singleLine(Self.mainClause(in: rewrite))
                    lines.append("Before applying the condition, compare the main clauses: \"\(first)\" and \"\(second)\". Then compare when each applies.")
                }
                return lines.joined(separator: "\n")
            }
            if review == .paraphrase {
                var lines = try ["Sentence one: " + singleLine(original), "Sentence two: " + singleLine(rewrite)]
                if !spellingHint.isEmpty { lines.append("Spelling hint: " + (try singleLine(spellingHint))) }
                if let question { lines.append(question) }
                return lines.joined(separator: "\n")
            }
            var lines = try ["Original message: " + singleLine(original), "Rewritten message: " + singleLine(rewrite)]
            if !spellingHint.isEmpty { lines.append("Spelling hint: " + (try singleLine(spellingHint))) }
            if !originalOnlyWords.isEmpty {
                lines.append("Words found only in the original: " + originalOnlyWords.joined(separator: ", ") + ".")
            }
            if !rewriteOnlyWords.isEmpty {
                lines.append("Words found only in the rewrite: " + rewriteOnlyWords.joined(separator: ", ") + ".")
            }
            let removed = self.removed.joined(separator: " ")
            let added = self.added.joined(separator: " ")
            switch (removed.isEmpty, added.isEmpty) {
            case (false, true):
                lines.append("Is the information conveyed by \"\(removed)\" still present in the rewrite? A missing detail makes the answer DIFFERENT.")
            case (true, true):
                lines.append("Ignoring spelling and case, check if the action, object, subject and scope are the same. Is this a faithful rewrite?")
            case (true, false):
                lines.append("Do the added words just express the same idea naturally, or do they add new information?")
            case (false, false):
                lines.append("Does \"\(removed)\" → \"\(added)\" preserve the intended meaning in these sentences?")
            }
            if removed.isEmpty && added.isEmpty && !pairs.isEmpty {
                lines.append("Possible spelling changes: " + pairs.joined(separator: ", ") + ". Does each fit the context? If so, and the same people, content and restrictions are in place, answer SAME.")
            }
            return lines.joined(separator: "\n")
        }

        private static func mainClause(in text: String) -> String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let marker = trimmed.range(of: #"(?i)\b(?:unless|if)\b"#, options: .regularExpression) else { return text }
            if marker.lowerBound == trimmed.startIndex, let comma = trimmed.firstIndex(of: ",") {
                return trimmed[trimmed.index(after: comma)...].trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return trimmed[..<marker.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        }

        private static func scope(in words: [String]) -> String? {
            guard let i = words.firstIndex(of: "only"), i + 1 < words.count else { return nil }
            return words[max(0, i - 2)..<min(words.count, i + 4)].joined(separator: " ")
        }

        private static func couldBeSpelling(_ a: String, _ b: String) -> Bool {
            guard (3...32).contains(a.utf8.count), (3...32).contains(b.utf8.count),
                  a.count >= 3, b.count >= 3, a.allSatisfy(\.isLetter), b.allSatisfy(\.isLetter) else { return false }
            if SpellingSuggestions.isSingleSpellingEdit(from: a, to: b) { return true }
            // Two dropped keystrokes inside the word: "diffent" → "different". Not an added
            // start or ending, which is a different word ("prove" → "approve", "react" → "reacted").
            guard a.count >= 5, b.count == a.count + 2, a.first == b.first, !b.hasPrefix(a) else { return false }
            var rest = Substring(b)
            for letter in a {
                guard let i = rest.firstIndex(of: letter) else { return false }
                rest = rest[rest.index(after: i)...]
            }
            return true
        }

        private static let token = try! NSRegularExpression(pattern: #"⟦\d+⟧|\w+(?:['’]\w+)*"#)

        private static func words(in text: String) -> [String] {
            let lower = text.lowercased() as NSString
            return token.matches(in: lower as String, range: NSRange(location: 0, length: lower.length))
                .map { lower.substring(with: $0.range) }
        }

        private static func unmatched(_ words: [String], against other: [String]) -> [String] {
            var available = other.reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
            var result: [String] = []
            for word in words {
                if let count = available[word], count > 0 {
                    available[word] = count - 1
                } else {
                    result.append(word)
                    if result.count == 32 { break }
                }
            }
            return result
        }
    }

    private static let negativeIf = try! NSRegularExpression(pattern:
        #"(?i)\bif[ \t]+([a-z]+(?:[ \t]+[a-z]+){0,3}?)[ \t]+(do|does)(?:n['’]t|[ \t]+not)[ \t]+([a-z]+)\b"#)

    /// Use the other passage's “unless” clause only when its subject and
    /// present-tense predicate agree. Leave every other word in place.
    static func normalizingException(in text: String, matching other: String) -> String {
        guard other.range(of: "unless", options: .caseInsensitive) != nil else { return text }
        let ns = text as NSString
        let result = NSMutableString(string: text)
        for match in negativeIf.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
            let prefix = ns.substring(to: match.range.location)
            let preceding = prefix.split(whereSeparator: \.isWhitespace).last?.lowercased()
            guard !["only", "even", "as", "what"].contains(preceding) else { continue }
            let subject = ns.substring(with: match.range(at: 1))
            let base = ns.substring(with: match.range(at: 3)).lowercased()
            let verb: String
            if ns.substring(with: match.range(at: 2)).lowercased() == "do" { verb = base }
            else if base == "have" { verb = "has" }
            else if base.hasSuffix("y"), let previous = base.dropLast().last, !"aeiou".contains(previous) {
                verb = String(base.dropLast()) + "ies"
            } else {
                verb = base + (["s", "sh", "ch", "x", "z", "o"].contains(where: base.hasSuffix) ? "es" : "s")
            }
            let clause = "unless \(subject) \(verb)"
            let pattern = #"(?i)\b"# + NSRegularExpression.escapedPattern(for: clause) + #"\b"#
            if let range = other.range(of: pattern, options: .regularExpression) {
                result.replaceCharacters(in: match.range, with: String(other[range]))
            }
        }
        return result as String
    }

    private static let factSpellings = ["curent": "current", "befor": "before"]

    static func correctedFactWord(_ lowercaseWord: String) -> String {
        factSpellings[lowercaseWord] ?? lowercaseWord
    }
    private static let relativeDays: Set<String> = ["today", "tomorrow", "yesterday", "tonight"]
    private static let timing: Set<String> = ["before", "after", "until"]
    private static let overridesCondition = try! NSRegularExpression(pattern: #"(?i)\b(?:even\s+if|regardless\s+(?:of|whether))\b"#)
    private static let uncertainty: Set<String> = ["might", "may", "maybe", "perhaps", "possibly", "probably"]
    // “Could you …” can be a polite request. As a replacement for “might”,
    // “could” calls for checking the meaning in context rather than a lexical veto.
    private static let possibleWording = uncertainty.union(["could"])
    private static let recommendation: Set<String> = ["should", "shoud", "ought", "must"]
    private static let completedAction = try! NSRegularExpression(pattern:
        #"(?i)\b(?:have|has|had)\s+(?:already\s+)?(?:[\p{L}]+ed|kept|done|sent|gone|seen|taken|made|written|given|been)\b"#)
    private static let participants: Set<String> = ["reviewer", "vendor", "recipient", "customer", "supplier",
                                                    "manager", "admin", "owner", "approver", "contractor"]
    private static let scopeQualifiers: Set<String> = ["current", "previous", "other", "anyone", "everyone"]
    private static let negation = try! NSRegularExpression(pattern:
        #"\b(?:no|not|never|without|unable|unverified|unrun|untested|unchecked|avoid|refrain|cant|couldnt|dont|doesnt|didnt|isnt|arent|wasnt|werent|wont)\b|n['’]t\b"#)
    private static let addressedName = try! NSRegularExpression(pattern: #"(?<=, )[\p{Lu}][\p{Ll}\p{M}]+(?=[.!?]|$)"#)
    private static let highImpactVerbs: Set<String> = [
        "delete", "discard", "erase", "destroy", "revoke", "publish", "remove", "cancel", "approve", "reject",
        "deploy", "ship", "send", "share", "transfer", "receive", "disagree", "oppose", "refuse", "skip", "bypass"
    ]
    private static let verbEquivalents = ["discard": "delete", "erase": "delete", "destroy": "delete",
                                          "remove": "delete", "ship": "send", "transfer": "send", "show": "share"]

    static func preservesExplicitFacts(_ original: String, in output: String) -> Bool {
        func words(_ text: String) -> Set<String> {
            let prose = ProtectedText.mask(text).text.lowercased()
                .replacingOccurrences(of: #"\b(any|every) one\b"#, with: "$1one", options: .regularExpression)
                // "by the end of the day" and "by EOD" mean today: a rewrite saying "today" adds no new day.
                .replacingOccurrences(of: #"\b(?:end of (?:the )?day|eod)\b"#, with: "end of today", options: .regularExpression)
            return Set(prose.split(whereSeparator: { !$0.isLetter }).map { correctedFactWord(String($0)) })
        }
        let source = words(original)
        let result = words(output)
        if !source.isDisjoint(with: recommendation), result.isDisjoint(with: recommendation),
           completedAction.firstMatch(in: output, range: NSRange(output.startIndex..., in: output)) != nil { return false }
        func containsNegation(_ text: String) -> Bool {
            let lower = ProtectedText.mask(text).text.lowercased()
            return negation.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)) != nil
        }
        func addressedNames(_ text: String) -> [String] {
            addressedName.matches(in: text, range: NSRange(text.startIndex..., in: text))
                .map { (text as NSString).substring(with: $0.range) }
        }
        // Check overt changes independently of the learned meaning check.
        guard source.intersection(relativeDays) == result.intersection(relativeDays) else { return false }
        let sourceTiming = source.intersection(timing)
        let resultTiming = result.intersection(timing)
        guard sourceTiming == resultTiming else { return false }
        guard (original.range(of: overridesCondition.pattern, options: .regularExpression) != nil) ==
                (output.range(of: overridesCondition.pattern, options: .regularExpression) != nil) else { return false }
        guard source.isDisjoint(with: uncertainty) || !result.isDisjoint(with: possibleWording) else { return false }
        guard containsNegation(normalizingException(in: original, matching: output)) == containsNegation(normalizingException(in: output, matching: original)) else { return false }
        guard source.intersection(participants) == result.intersection(participants),
              source.intersection(scopeQualifiers) == result.intersection(scopeQualifiers),
              addressedNames(original) == addressedNames(output) else { return false }
        let addedActions = result.intersection(highImpactVerbs).map { verbEquivalents[$0] ?? $0 }
        let originalActions: Set<String> = Set(source.map { verbEquivalents[$0] ?? $0 })
        return addedActions.allSatisfy(originalActions.contains)
    }
}
