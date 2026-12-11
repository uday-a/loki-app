// Swift port of two LanguageTool rules that are written in Java rather than
// in its rule files: AvsAnRule (EN_A_VS_AN) and EnglishWordRepeatRule /
// WordRepeatRule (ENGLISH_WORD_REPEAT_RULE).
// LanguageTool: Copyright (C) Daniel Naber and the LanguageTool contributors,
// LGPL 2.1 or later (https://github.com/languagetool-org/languagetool).
// The a/an word lists (det_a.txt, det_an.txt) are LanguageTool data, shipped
// unchanged with the rule files.
import Foundation

extension LanguageToolRules {
    /// The two Java rules, given LanguageTool's det_a.txt / det_an.txt.
    struct JavaRules {
        let requiresA: WordList
        let requiresAn: WordList

        struct WordList {
            var lower: Set<String> = []
            var exact: Set<String> = []   // lines starting with "*" are case-sensitive

            init(_ url: URL) throws {
                for line in try String(contentsOf: url, encoding: .utf8).split(whereSeparator: \.isNewline) {
                    let entry = line.trimmingCharacters(in: .whitespaces)
                    if entry.isEmpty || entry.hasPrefix("#") { continue }
                    if entry.hasPrefix("*") { exact.insert(String(entry.dropFirst())) } else { lower.insert(entry.lowercased()) }
                }
            }

            func contains(_ word: String) -> Bool { lower.contains(word.lowercased()) || exact.contains(word) }
        }

        init(detA: URL, detAn: URL) throws {
            requiresA = try WordList(detA)
            requiresAn = try WordList(detAn)
        }

        func matches(in tokens: [Token], text: String) -> [Match] {
            aVersusAn(tokens) + repeatedWords(tokens, text: text)
        }

        // MARK: a / an

        enum Determiner { case a, an, either, unknown }

        private static let openers: Set<String> = ["(", "[", "{", "\"", "“", "‘", "-", "–", "—"]
        private static let delimiter = try! NSRegularExpression(pattern: #"^[-"“'‘()\[\]]+$"#)
        private static let cleanup = try! NSRegularExpression(pattern: #"[^αa-zA-Z0-9.;,:']"#)
        private static let anPrefixes = try! NSRegularExpression(pattern: "^(unidentif|uni[mn])[a-z]+$", options: .caseInsensitive)
        private static let anExceptionPrefixes = try! NSRegularExpression(pattern: "^(eu|one|uni|u[rst][aeiou])[a-z]*$", options: .caseInsensitive)

        private static func fullMatch(_ re: NSRegularExpression, _ s: String) -> Bool {
            re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil
        }

        func determiner(for token: Token) -> Determiner {
            var word = token.text
            let parts = word.split(whereSeparator: { $0 == "-" || $0 == "'" }).map(String.init)
            if let first = parts.first, first.lowercased() != "a" { word = first }   // "one-way" → "one"; not "A-levels"
            if token.spaceBefore || word != "-" {
                word = Self.cleanup.stringByReplacingMatches(in: word, range: NSRange(location: 0, length: (word as NSString).length), withTemplate: "")
                if word.isEmpty { return .unknown }
            }
            var result = Determiner.unknown
            if requiresA.contains(word) { result = .a }
            if requiresAn.contains(word) { result = result == .a ? .either : .an }
            guard result == .unknown else { return result }
            let letters = word.filter(\.isLetter)
            let allUpper = word == word.uppercased()
            let mixed = !allUpper && letters != letters.lowercased() && !(letters.first?.isUppercase == true && letters.dropFirst() == letters.dropFirst().lowercased())
            if allUpper || mixed { return .unknown }   // abbreviations: pronunciation unknown
            if Self.fullMatch(Self.anPrefixes, token.text) { return .an }
            if let c = word.first?.lowercased().first, "aeiou".contains(c), !Self.fullMatch(Self.anExceptionPrefixes, token.text) { return .an }
            return .a
        }

        private func aVersusAn(_ tokens: [Token]) -> [Match] {
            var out: [Match] = []
            var article = 0
            for i in 1..<tokens.count {
                let token = tokens[i]
                // Only a free-standing article: not "Qur'an", "3.a", "a[1]", "an' Slats"; not "a and b".
                if article > 0, tokens[article].spaceBefore || article == 1 || Self.openers.contains(tokens[article - 1].text),
                   token.spaceBefore || i > article + 1, !["and", "or", "&", "a", "an"].contains(token.lower) {
                    let a = tokens[article].text
                    let atStart = article == 1
                    let isA = atStart ? a.lowercased() == "a" : a == "a"
                    let isAn = atStart ? a.lowercased() == "an" : a == "an"
                    let wanted = determiner(for: token)
                    let capital = a.first?.isUppercase == true
                    if isA && wanted == .an {
                        out.append(Match(ruleID: "EN_A_VS_AN", range: tokens[article].range,
                                         message: "Use “an” before a vowel sound, e.g. “an article”, “an hour”.", suggestions: [capital ? "An" : "an"]))
                    } else if isAn && wanted == .a {
                        out.append(Match(ruleID: "EN_A_VS_AN", range: tokens[article].range,
                                         message: "Use “a” before a consonant sound, e.g. “a sentence”, “a university”.", suggestions: [capital ? "A" : "a"]))
                    }
                }
                let next = i + 1 < tokens.count ? tokens[i + 1].text : ""
                if ["a", "an"].contains(token.lower) {
                    article = i
                } else if (next as NSString).length > 1, token.spaceBefore, Self.fullMatch(Self.delimiter, token.text) {
                    // skip the quote in: an "industry party"
                } else {
                    article = 0
                }
            }
            return out
        }

        // MARK: repeated words

        /// Pairs LanguageTool allows ("ha ha", "bye bye", names like "Walla Walla").
        private static let allowedRepeats: Set<String> = [
            "aye", "blah", "mau", "uh", "paw", "cha", "yum", "wop", "woop", "fnarr", "fnar", "ha", "omg", "boo", "tick", "twinkle", "ta", "la", "x",
            "hi", "ho", "heh", "jay", "walla", "sri", "hey", "hah", "oh", "ouh", "chop", "ring", "beep", "bleep", "yeah", "gout", "quack", "meow",
            "squawk", "whoa", "si", "honk", "brum", "chi", "santorio", "lapu", "chow", "shh", "yummy", "boom", "bye", "ah", "aah", "bang", "woof",
            "wink", "yes", "tsk", "hush", "ding", "choo", "miu", "tuk", "yadda", "doo", "sapiens", "tse", "no", "bora",
            // These depend on word tags in LanguageTool ("had had time", "that that is", "pass her her phone",
            // "the can can hold"); without tags they are always allowed, so they never false-alarm.
            "had", "her", "can",
        ]
        private static let determiners: Set<String> = ["the", "a", "an", "this", "these", "those", "every", "each"]
        /// Case-sensitive names (WordRepeatRule).
        private static let allowedNames: Set<String> = ["Phi", "Li", "Xiao", "Duran", "Wagga", "Abdullah", "Nwe", "Pago", "Cao"]
        private static let singleLetter = try! NSRegularExpression(pattern: "^[a-z]$", options: .caseInsensitive)

        private func repeatedWords(_ tokens: [Token], text: String) -> [Match] {
            var out: [Match] = []
            var previous = ""
            for i in 1..<tokens.count {
                let word = tokens[i].text
                if Self.isWord(word), previous.lowercased() == word.lowercased(), !ignore(tokens, i) {
                    let range = NSRange(location: tokens[i - 1].range.location, length: NSMaxRange(tokens[i].range) - tokens[i - 1].range.location)
                    out.append(Match(ruleID: "ENGLISH_WORD_REPEAT_RULE", range: range, message: "Possible typo: you repeated a word.", suggestions: [previous]))
                }
                previous = word
            }
            return out
        }

        private static func isWord(_ token: String) -> Bool {
            if token.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation }) { return false }
            if !token.isEmpty, token.allSatisfy({ $0.isNumber || $0 == " " }) { return false }
            if token.count == 1, let c = token.first, !c.isLetter { return false }
            return true
        }

        private func ignore(_ tokens: [Token], _ i: Int) -> Bool {
            let word = tokens[i].text, lower = tokens[i].lower
            let prev = tokens[i - 1].text
            func text(_ k: Int) -> String { k >= 0 && k < tokens.count ? tokens[k].text : "" }
            let next = text(i + 1).lowercased()
            if ["did", "do", "does"].contains(lower), next == "n't" { return true }
            if lower == "hip", next == "hooray" { return true }
            if lower == "bam", next == "bigelow" { return true }
            if lower == "wild", next == "west" { return true }
            if lower == "far", next == "away" { return true }
            if lower == "so", next == "much" || next == "many" { return true }
            if lower == "s", ["'", "’", "`", "´", "‘"].contains(text(i - 2)) { return true }
            if lower == "in", text(i - 3).range(of: "^(log(ged|s)?|sign(ed|s)?)$", options: .regularExpression) != nil { return true }
            if lower == "in", text(i - 2).range(of: "^(log(ged|s)?|sign(ed|s)?)$", options: .regularExpression) != nil { return true }
            if lower == "a" || lower == "on", text(i - 2) == "." { return true }
            // Three in a row ("very very very") is emphasis.
            if next == lower || (i > 1 && text(i - 2).lowercased() == lower) { return true }
            let single = { (s: String) in Self.fullMatch(Self.singleLetter, s) }
            if single(word), i > 1, single(text(i - 2)), single(text(i + 1)) { return true }
            if Self.allowedRepeats.contains(lower) { return true }
            if lower == "that", !Self.determiners.contains(next) { return true }   // "that that is" is fine; "that that this" is not
            if lower == "wait", i == 2 { return true }
            if (prev == "may" && word == "May") || (prev == "May" && word == "may") || (text(1) == "May" && text(2) == "May") { return true }
            if (prev == "will" && word == "Will") || (prev == "Will" && word == "will") || (text(1) == "Will" && text(2) == "Will") { return true }
            if Self.allowedNames.contains(word), prev == word { return true }
            return false
        }
    }
}
