@preconcurrency import ApplicationServices
import Foundation

extension AccessibilityService {
    private static let sentenceAbbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "st", "vs", "e.g", "i.e", "u.s", "a.m", "p.m",
        // Titles that precede a name and so virtually never end a sentence.
        // Post-name suffixes (jr, sr) are excluded on purpose: they do end
        // sentences ("...met John Jr. He left.").
        "prof", "hon", "rev", "gen", "sgt", "capt", "lt", "col", "sen", "rep", "gov",
    ]

    private static func isDigit(_ char: unichar) -> Bool {
        char >= 48 && char <= 57
    }

    private static func isLetter(_ char: unichar) -> Bool {
        (char >= 65 && char <= 90) || (char >= 97 && char <= 122)
    }

    /// Whether the character at `index` ends a sentence. A '.' does not when it sits
    /// between digits (1.2), inside a dotted abbreviation (U.S, e.g), or right after
    /// a known abbreviation (Mr, Dr, vs, ...).
    private static func isSentenceTerminator(in nsString: NSString, at index: Int) -> Bool {
        let char = nsString.character(at: index)
        guard let scalar = UnicodeScalar(char) else { return false }

        if scalar == "?" || scalar == "!" || scalar == "\n"
            || scalar == "\u{3002}" || scalar == "\u{FF01}" || scalar == "\u{FF1F}" {
            return true
        }
        guard scalar == "." else { return false }

        // Decimal point between digits, e.g. 1.2
        if index > 0 && index + 1 < nsString.length
            && isDigit(nsString.character(at: index - 1))
            && isDigit(nsString.character(at: index + 1)) {
            return false
        }

        // Dot immediately followed by a letter or digit is inside a token, e.g. U.S or e.g
        if index + 1 < nsString.length {
            let next = nsString.character(at: index + 1)
            if isLetter(next) || isDigit(next) {
                return false
            }
        }

        // Ellipsis that trails off mid-sentence, e.g. "Wait... what?"
        if (index > 0 && nsString.character(at: index - 1) == 46)
            || (index + 1 < nsString.length && nsString.character(at: index + 1) == 46) {
            var next = index
            while next < nsString.length, nsString.character(at: next) == 46 || nsString.character(at: next) == 32 { next += 1 }
            if next < nsString.length, let u = UnicodeScalar(nsString.character(at: next)),
               CharacterSet.lowercaseLetters.contains(u) {
                return false
            }
        }

        // Known abbreviation immediately before the dot, e.g. Mr. or U.S.
        var wordStart = index
        while wordStart > 0 {
            let prev = nsString.character(at: wordStart - 1)
            if isLetter(prev) || prev == 46 { // letter or '.'
                wordStart -= 1
            } else {
                break
            }
        }
        let word = nsString.substring(with: NSRange(location: wordStart, length: index - wordStart))
        if sentenceAbbreviations.contains(word.lowercased()) {
            return false
        }

        return true
    }

    /// Characters that close a quoted/bracketed span and so belong to the
    /// sentence whose terminator they follow: the `"` in `She said "hi."`
    /// is part of that sentence, not the next one.
    private static func isSentenceCloser(_ char: unichar) -> Bool {
        switch char {
        case 34, 39, 41, 93, 125, 187, 8217, 8221, 0x300D, 0x300F: return true // " ' ) ] } » ’ ” 」 』
        default: return false
        }
    }

    private static func isTerminatorClusterChar(_ char: unichar) -> Bool {
        char == 46 || char == 33 || char == 63 || char == 0x3002 || char == 0xFF01 || char == 0xFF1F // . ! ? 。 ！ ？
    }

    /// Splits text into sentences with their UTF-16 ranges, using the same
    /// terminator rules as caret sentence extraction.
    static func sentences(in text: String) -> [(String, CFRange)] {
        var result: [(String, CFRange)] = []
        let ns = text as NSString
        let total = ns.length
        var location = 0
        while location < total {
            // Newlines separate sentences but belong to neither; step over
            // them so iteration reaches the next line's sentence.
            if ns.character(at: location) == 10 {
                location += 1
                continue
            }
            let (sentence, range) = sentenceRange(in: text, at: location)
            let next = range.location + range.length
            guard next > location else {
                // sentenceRange fell back to the previous sentence because
                // location sits in whitespace after its terminator; step
                // forward instead of emitting it twice.
                location += 1
                continue
            }
            if !sentence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result.append((sentence, range))
            }
            location = next
        }
        return result
    }

    /// Longest field rewritten whole; beyond it, the paragraph at the caret.
    static let fieldScopeCap = 1500

    /// What a caret (no selection) rewrites: the whole field when it's at most
    /// `cap` UTF-16 units, else the paragraph at the caret, else (paragraph
    /// empty or itself too long) the sentence. Leading/trailing whitespace is
    /// left out so a replace keeps the field's own spacing and newlines.
    internal static func fieldScope(in text: String, at location: Int, cap: Int = fieldScopeCap) -> (String, CFRange) {
        let ns = text as NSString
        let loc = max(0, min(location, ns.length))
        if ns.length <= cap {
            return trimmed(ns, NSRange(location: 0, length: ns.length))
        }
        let before = ns.range(of: "\n", options: .backwards, range: NSRange(location: 0, length: loc))
        let start = before.location == NSNotFound ? 0 : before.location + 1
        let after = ns.range(of: "\n", options: [], range: NSRange(location: loc, length: ns.length - loc))
        let end = after.location == NSNotFound ? ns.length : after.location
        let paragraph = trimmed(ns, NSRange(location: start, length: end - start))
        if paragraph.0.isEmpty || paragraph.1.length > cap {
            let sentence = sentenceRange(in: text, at: loc)
            return sentence.1.length <= cap ? sentence : ("", CFRange(location: loc, length: 0))
        }
        return paragraph
    }

    private static func trimmed(_ ns: NSString, _ range: NSRange) -> (String, CFRange) {
        var lo = range.location, hi = range.location + range.length
        let space = CharacterSet.whitespacesAndNewlines
        while lo < hi, let u = Unicode.Scalar(ns.character(at: lo)), space.contains(u) { lo += 1 }
        while hi > lo, let u = Unicode.Scalar(ns.character(at: hi - 1)), space.contains(u) { hi -= 1 }
        return (ns.substring(with: NSRange(location: lo, length: hi - lo)), CFRange(location: lo, length: hi - lo))
    }

    /// Returns the sentence enclosing the UTF-16 `location`, with its range in the text.
    internal static func sentenceRange(in text: String, at location: Int) -> (String, CFRange) {
        let nsString = text as NSString
        let clampedLoc = max(0, min(location, nsString.length))

        var start = 0
        var i = clampedLoc - 1
        while i >= 0 {
            if isSentenceTerminator(in: nsString, at: i) {
                start = i + 1
                break
            }
            i -= 1
        }
        if start > 0 {
            while start < clampedLoc && isTerminatorClusterChar(nsString.character(at: start)) {
                start += 1
            }
            while start < clampedLoc && isSentenceCloser(nsString.character(at: start)) {
                start += 1
            }
        }

        var end = nsString.length
        var j = clampedLoc
        while j < nsString.length {
            if isSentenceTerminator(in: nsString, at: j) {
                if nsString.character(at: j) == 10 {
                    end = j
                } else {
                    end = j + 1
                    while end < nsString.length && isTerminatorClusterChar(nsString.character(at: end)) {
                        end += 1
                    }
                    while end < nsString.length && isSentenceCloser(nsString.character(at: end)) {
                        end += 1
                    }
                }
                break
            }
            j += 1
        }

        while start < end && nsString.character(at: start) == 32 {
            start += 1
        }

        let range = NSRange(location: start, length: max(0, end - start))
        let sentence = nsString.substring(with: range)

        if sentence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var back = start - 1
            while back >= 0 {
                let ch = nsString.character(at: back)
                if ch == 32 || ch == 10 { back -= 1 } else { break }
            }
            if back >= 0 && back < clampedLoc && isSentenceTerminator(in: nsString, at: back) {
                return sentenceRange(in: text, at: back)
            }
        }

        return (sentence, CFRange(location: range.location, length: range.length))
    }
}
