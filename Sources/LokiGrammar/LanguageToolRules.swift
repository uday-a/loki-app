import Foundation

/// Phase 1 of the native grammar rules (ai_docs/grammar-rules-plan.md): a
/// Swift engine that reads LanguageTool's English rule files (LGPL, shipped
/// unchanged as data) and runs the rules that need no word tags, stems or
/// Java code. A rule using anything the engine cannot evaluate is left out,
/// never guessed. Not wired into the app yet.
final class LanguageToolRules: @unchecked Sendable {
    struct Match: Equatable {
        let ruleID: String
        let range: NSRange          // UTF-16, in the checked text
        let message: String
        let suggestions: [String]
    }

    var rules: [Rule] = []
    /// Why rules were left out, by reason.
    var skipped: [String: Int] = [:]
    private var byFirstWord: [String: [Int]] = [:]
    private var unindexed: [Int] = []
    var unindexedCount: Int { unindexed.count }

    private static let spacesBetweenTags = try! NSRegularExpression(pattern: "> <")
    static let keptSpace = "\u{E000}"

    /// Rules already loaded (from compiled rule data).
    init(rules: [Rule], skipped: [String: Int]) {
        self.rules = rules
        self.skipped = skipped
        buildIndex()
    }

    /// Loads `grammar.xml` / `style.xml` style files.
    init(files: [URL]) throws {
        for url in files { try autoreleasepool {
            // XMLDocument drops whitespace-only text, but "<match no="2"/> <match no="3"/>"
            // needs its space: keep spaces between two tags as a placeholder.
            let raw = try String(contentsOf: url, encoding: .utf8)
            let ns = raw as NSString, dtdEnd = ns.range(of: "]>")
            let from = dtdEnd.location == NSNotFound ? 0 : NSMaxRange(dtdEnd)   // not inside the entity declarations
            let kept = Self.spacesBetweenTags.stringByReplacingMatches(
                in: raw, range: NSRange(location: from, length: ns.length - from), withTemplate: ">\(Self.keptSpace)<")
            let doc = try XMLDocument(xmlString: kept, options: [])
            guard let root = doc.rootElement() else { return }
            for category in root.elements(forName: "category") where category.attr("default") != "off" {
                for child in category.children ?? [] {
                    guard let el = child as? XMLElement else { continue }
                    if el.name == "rule" { add(el, id: el.attr("id") ?? "", group: nil) }
                    if el.name == "rulegroup" {
                        guard el.attr("default") != "off", el.attr("default") != "temp_off", !(el.attr("tags") ?? "").contains("picky") else {
                            skipped["off by default", default: 0] += el.elements(forName: "rule").count; continue
                        }
                        let groupAnti = el.elements(forName: "antipattern")
                        for (n, rule) in el.elements(forName: "rule").enumerated() {
                            add(rule, id: "\(el.attr("id") ?? "")[\(n + 1)]", group: groupAnti)
                        }
                    }
                }
            }
        } }
        buildIndex()
    }

    /// Index each rule under the keys of one element it cannot match without:
    /// its words (or stems), else the word tags it needs ("\tNNS"), so a sentence
    /// only tries rules whose required word or tag it contains.
    private func buildIndex() {
        byFirstWord = [:]; unindexed = []; requiredSets = []
        let tags = (tagger?.tagSet ?? []).union(disambiguator?.tagSet ?? []).union(["SENT_START", "SENT_END"])
        for (i, rule) in rules.enumerated() {
            var keys = rule.pattern.elements.lazy.compactMap { Self.requiredWords($0) }.first
            if keys == nil, tagger != nil {
                for e in rule.pattern.elements where e.min >= 1 && !e.sentStart && !e.test.posNegate {
                    guard let pos = e.test.pos, !pos.matches(nil) else { continue }
                    let k = Set(tags.filter { pos.matches($0) }.map { "\t" + $0 })
                    if !k.isEmpty, keys == nil || k.count < keys!.count { keys = k }
                }
            }
            if let keys { for k in keys { byFirstWord[k, default: []].append(i) } } else { unindexed.append(i) }
            // Every other element with known words: the sentence must have one of each.
            requiredSets.append(rule.pattern.elements.compactMap { Self.requiredWords($0) }.filter { $0 != keys })
        }
    }
    /// Per rule: word sets the sentence must each intersect (checked before matching).
    private var requiredSets: [[Set<String>]] = []
    /// The lowercased words an element must be one of, when that is knowable:
    /// plain text, or a regex that is only alternatives of words ("he|she|it", "cuts?").
    static func requiredWords(_ e: Element, lemmas: Bool = true) -> Set<String>? {
        guard e.min >= 1, !e.negate, !e.sentStart else { return nil }
        if !lemmas && e.test.inflected { return nil }
        switch e.matcher {
        case .text(_, let lower): return [lower]
        case .words(let set): return Set(set.map { $0.lowercased() })
        case .regex: return nil
        case .any: return nil
        }
    }

    private func add(_ el: XMLElement, id: String, group: [XMLElement]?) {
        if el.attr("default") == "off" || el.attr("default") == "temp_off" || (el.attr("tags") ?? "").contains("picky") {
            skipped["off by default", default: 0] += 1; return
        }
        do {
            rules.append(try Rule(el, id: id, groupAntipatterns: group ?? []))
        } catch let error as Unsupported {
            skipped[error.reason, default: 0] += 1
        } catch {
            skipped["other", default: 0] += 1
        }
    }

    /// All matches in `text`, one per range (first rule wins), in text order.
    /// a/an and repeated words: LanguageTool's Java rules, ported (LanguageToolJavaRules.swift).
    var javaRules: JavaRules?
    /// Word tags and stems (LanguageToolTagger.swift). Without them, tag rules never match.
    var tagger: Tagger? { didSet { buildIndex() } }
    var disambiguator: Disambiguator? { didSet { buildIndex() } }
    /// Idiom phrase tables for what LanguageTool's rules miss (IdiomPhrases.swift); run last.
    var idiomPhrases: IdiomPhrases?

    /// Tokens of one sentence with their readings, after disambiguation.
    func analyze(_ text: String, _ sentence: NSRange) -> [Token] {
        var tokens = Self.tokenize(text, in: sentence)
        tagger?.tag(&tokens)
        disambiguator?.apply(&tokens)
        return tokens
    }

    func check(_ text: String, only ruleIDs: Set<String>? = nil) -> [Match] {
        var out: [Match] = []
        var taken: [NSRange] = []
        for sentence in Self.sentences(in: text) {
            let tokens = analyze(text, sentence)
            guard tokens.count > 1 else { continue }
            var candidates = Set(unindexed)
            var keys: Set<String> = ["\tSENT_START", "\tSENT_END"]
            for token in tokens.dropFirst() {
                keys.insert(token.lower)
                for r in token.readings {
                    if let l = r.lemma { keys.insert(l.lowercased()) }
                    if let t = r.tag { keys.insert("\t" + t) }
                }
            }
            for k in keys { candidates.formUnion(byFirstWord[k] ?? []) }
            for match in javaRules?.matches(in: tokens, text: text) ?? [] where ruleIDs?.contains(match.ruleID) ?? true {
                taken.append(match.range)
                out.append(match)
            }
            for index in candidates.sorted() {
                let rule = rules[index]
                if let ruleIDs, !ruleIDs.contains(rule.id) { continue }
                if !requiredSets[index].allSatisfy({ !$0.isDisjoint(with: keys) }) { continue }
                for match in rule.matches(in: tokens, text: text, synthesis: synthesis) where !taken.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                    taken.append(match.range)
                    out.append(match)
                }
            }
        }
        for match in idiomPhrases?.matches(in: text) ?? [] where ruleIDs?.contains(match.ruleID) ?? true {
            guard !taken.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) else { continue }
            taken.append(match.range)
            out.append(match)
        }
        return out.sorted { $0.range.location < $1.range.location }
    }

    // MARK: - Tokens

    /// One dictionary reading of a token: its stem and word tag (nil when untagged).
    struct Reading: Equatable {
        var lemma: String?
        var tag: String?
    }

    struct Token {
        let text: String
        let lower: String
        let range: NSRange
        let spaceBefore: Bool
        var isSentenceStart = false
        var isLast = false
        var readings: [Reading] = [Reading()]
    }

    /// Sentence ranges: after . ! ? (plus closing quotes) followed by space, and at line breaks.
    static func sentences(in text: String) -> [NSRange] {
        let ns = text as NSString
        var out: [NSRange] = []
        var start = 0, i = 0
        let n = ns.length
        func isSpace(_ c: unichar) -> Bool { c == 32 || c == 9 || c == 0xA0 }
        while i < n {
            let c = ns.character(at: i)
            if c == 10 || c == 13 {
                if i > start { out.append(NSRange(location: start, length: i - start)) }
                start = i + 1
            } else if c == 46 || c == 33 || c == 63 {
                if c == 46 {
                    var k = i
                    while k > start, CharacterSet.letters.contains(Unicode.Scalar(ns.character(at: k - 1)) ?? " ") { k -= 1 }
                    if abbreviations.contains(ns.substring(with: NSRange(location: k, length: i - k)).lowercased()) { i += 1; continue }
                }
                var j = i + 1
                while j < n, [46, 33, 63, 34, 39, 41, 0x201D, 0x2019].contains(ns.character(at: j)) { j += 1 }
                if j < n, isSpace(ns.character(at: j)) {
                    out.append(NSRange(location: start, length: j - start))
                    start = j; i = j; continue
                }
            }
            i += 1
        }
        if n > start { out.append(NSRange(location: start, length: n - start)) }
        return out
    }

    private static let contractionSuffixes = ["'s", "'re", "'m", "'ve", "'ll", "'d"]
    /// Words LanguageTool splits before "n't" ("do" + "n't"); any other
    /// apostrophe is a token of its own ("coldn" + "'" + "t").
    private static let notHeads: Set<String> = ["do", "does", "did", "is", "are", "was", "were", "has", "have", "had", "could",
                                                "should", "would", "must", "need", "might", "ca", "wo", "ai", "sha", "dare", "ought", "may"]
    private static let keptWhole: Set<String> = ["o'clock", "n't", "ma'am", "ne'er", "e'er", "o'er"]
    /// Abbreviations a sentence never ends on ("e. g.", "Ph. D.", "Oct. 20").
    private static let abbreviations: Set<String> = ["e", "g", "i", "a", "b", "c", "d", "p", "s", "u", "v", "eg", "ie", "etc", "al", "vs", "mr", "mrs", "ms", "dr", "prof", "st",
        "ph", "sc", "jr", "sr", "inc", "ltd", "co", "no", "vol", "fig", "approx", "dept", "est", "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec", "tr", "ed", "eng"]
    private static let urlPattern = try! NSRegularExpression(pattern: #"(?:https?://|www\.)[^\s<>"]+[^\s<>".,;:!?)\]]|[\w.+-]+@[\w-]+(?:\.[\w-]+)+"#, options: [.caseInsensitive])

    /// LanguageTool-style English tokens for one sentence: words (with inner
    /// hyphens, digit groups and apostrophes), contractions split off ("do" +
    /// "n't", "it" + "'s"), every other character on its own. Token 0 is the
    /// virtual sentence start.
    static func tokenize(_ text: String, in sentence: NSRange) -> [Token] {
        let ns = text as NSString
        var tokens = [Token(text: "", lower: "", range: NSRange(location: sentence.location, length: 0), spaceBefore: false, isSentenceStart: true, readings: [Reading(tag: "SENT_START")])]
        let end = NSMaxRange(sentence)
        var i = sentence.location
        var space = false
        func scalar(at k: Int) -> Unicode.Scalar? {
            guard k < end else { return nil }
            let c = ns.character(at: k)
            if UTF16.isLeadSurrogate(c), k + 1 < end {
                let trail = ns.character(at: k + 1)
                return Unicode.Scalar(0x10000 + ((UInt32(c) - 0xD800) << 10) + (UInt32(trail) - 0xDC00))
            }
            return Unicode.Scalar(c)
        }
        func isWord(_ s: Unicode.Scalar?) -> Bool {
            guard let s else { return false }
            return s.properties.isAlphabetic || s.properties.numericType != nil || s.properties.generalCategory == .nonspacingMark || s == "_"
        }
        while i < end {
            guard let s = scalar(at: i) else { i += 1; continue }
            let width = s.value > 0xFFFF ? 2 : 1
            if s.properties.isWhitespace { space = true; i += width; continue }
            if isWord(s), let url = urlPattern.firstMatch(in: text, options: [.anchored], range: NSRange(location: i, length: end - i)) {
                let t = ns.substring(with: url.range)
                tokens.append(Token(text: t, lower: t.lowercased(), range: url.range, spaceBefore: space))
                i = NSMaxRange(url.range); space = false; continue
            }
            if isWord(s) {
                var j = i + width
                while let t = scalar(at: j) {
                    let w = t.value > 0xFFFF ? 2 : 1
                    if isWord(t) { j += w; continue }
                    let next = scalar(at: j + w)
                    if (t == "-" || t == "'" || t == "’") && isWord(next) && isWord(scalar(at: j - 1)) { j += w; continue }
                    break
                }
                appendWord(ns.substring(with: NSRange(location: i, length: j - i)), at: i, space: space, into: &tokens)
                i = j
            } else {
                // A leading apostrophe on a suffix ("'s" after a quote-less word is already handled).
                let range = NSRange(location: i, length: width)
                let t = ns.substring(with: range)
                tokens.append(Token(text: t, lower: t.lowercased(), range: range, spaceBefore: space))
                i += width
            }
            space = false
        }
        if tokens.count > 1 { tokens[tokens.count - 1].isLast = true }
        return tokens
    }

    private static func appendWord(_ word: String, at location: Int, space: Bool, into tokens: inout [Token]) {
        let normalized = word.replacingOccurrences(of: "’", with: "'")
        let lower = normalized.lowercased()
        func plain(_ w: String, _ loc: Int, _ sp: Bool) {
            tokens.append(Token(text: w, lower: w.lowercased(), range: NSRange(location: loc, length: (w as NSString).length), spaceBefore: sp))
        }
        guard normalized.contains("'"), !keptWhole.contains(lower) else { plain(word, location, space); return }
        let apostrophes = normalized.filter { $0 == "'" }.count
        // A contraction splits only in lowercase or in an all-capitals word ("IT'S"); "We'RE" and "don'T" split apart.
        let caseFits = { (tail: String) in tail == tail.lowercased() || normalized == normalized.uppercased() }
        if apostrophes == 1 {
            if lower.hasSuffix("n't"), notHeads.contains(String(lower.dropLast(3))), caseFits(String(normalized.suffix(3))) {
                let head = (word as NSString).length - 3
                plain(String(word.prefix(word.count - 3)), location, space)
                tokens.append(Token(text: "n't", lower: "n't", range: NSRange(location: location + head, length: 3), spaceBefore: false))
                return
            }
            // A contraction suffix in lowercase or capitals ("it's", "IT'S"); "I'Ve" splits apart.
            let tail = String(normalized[normalized.firstIndex(of: "'")!...])
            if contractionSuffixes.contains(tail.lowercased()), caseFits(tail), normalized.first != "'" {
                let head = (word as NSString).length - (tail as NSString).length
                plain(String(word.prefix(word.count - tail.count)), location, space)
                tokens.append(Token(text: tail, lower: tail.lowercased(), range: NSRange(location: location + head, length: (tail as NSString).length), spaceBefore: false))
                return
            }
        }
        // Any other apostrophe stands alone: "your" "'" "e", "O" "'" "Brien".
        var offset = 0, first = true
        for (n, piece) in word.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "'" || $0 == "’" }).enumerated() {
            if n > 0 {
                let mark = (word as NSString).substring(with: NSRange(location: offset, length: 1))
                tokens.append(Token(text: mark, lower: mark, range: NSRange(location: location + offset, length: 1), spaceBefore: false))
                offset += 1
            }
            if !piece.isEmpty { plain(String(piece), location + offset, first ? space : false); offset += (String(piece) as NSString).length }
            first = false
        }
    }

    // MARK: - Rules

    struct Unsupported: Error { let reason: String }

    enum Matcher {
        case any
        case text(String, lower: String)
        /// A regex that is only alternatives of plain words ("team|project|groups?"), as a set:
        /// exact words when case-sensitive, else lowercased.
        case words(Set<String>)
        case regex(LazyRegex)

        /// `lower` is `s.lowercased()`.
        func matches(_ s: String, lower: String, caseSensitive: Bool) -> Bool {
            switch self {
            case .any: return true
            case .text(let t, let l): return caseSensitive ? s == t : lower == l
            case .words(let set): return set.contains(caseSensitive ? s : lower)
            case .regex(let lazy):
                guard let re = lazy.regex else { return false }
                let ns = s as NSString
                return re.firstMatch(in: s, options: [.anchored], range: NSRange(location: 0, length: ns.length))?.range.length == ns.length
            }
        }
    }

    /// Compiled on first use: most rules never run on a given text, and a
    /// compiled ICU regex costs kilobytes. One instance per distinct pattern.
    final class LazyRegex: @unchecked Sendable {
        let pattern: String
        let options: NSRegularExpression.Options
        private var compiled: NSRegularExpression??
        private let compileLock = NSLock()   // checks may run on several threads
        var regex: NSRegularExpression? {
            compileLock.lock(); defer { compileLock.unlock() }
            if let compiled { return compiled }
            let r = try? NSRegularExpression(pattern: pattern, options: options)
            compiled = .some(r)
            return r
        }
        private init(_ pattern: String, _ options: NSRegularExpression.Options) { self.pattern = pattern; self.options = options }

        private static let lock = NSLock()
        nonisolated(unsafe) private static var shared: [String: LazyRegex] = [:]
        static func make(_ pattern: String, options: NSRegularExpression.Options) -> LazyRegex {
            lock.lock(); defer { lock.unlock() }
            let key = "\(options.rawValue)\u{1}\(pattern)"
            if let r = shared[key] { return r }
            let r = LazyRegex(pattern, options); shared[key] = r; return r
        }
    }

    /// A word-tag test: exact tag or full-match regex. "UNKNOWN" matches an untagged reading.
    final class PosTest: @unchecked Sendable {
        let pattern: String
        let regexp: Bool
        private lazy var regex: NSRegularExpression? = regexp ? try? NSRegularExpression(pattern: "^(?:\(pattern))$") : nil
        private lazy var unknown: Bool = regexp ? (regex?.firstMatch(in: "UNKNOWN", range: NSRange(location: 0, length: 7)) != nil) : pattern == "UNKNOWN"
        private var cache: [String: Bool] = [:]

        private init(pattern: String, regexp: Bool) {
            self.pattern = pattern
            self.regexp = regexp
        }

        private static let lock = NSLock()
        nonisolated(unsafe) private static var shared: [String: PosTest] = [:]
        /// One shared test per distinct tag pattern (thousands of elements reuse a few hundred).
        static func make(_ pattern: String, regexp: Bool) -> PosTest {
            lock.lock(); defer { lock.unlock() }
            let key = (regexp ? "r" : "e") + pattern
            if let t = shared[key] { return t }
            let t = PosTest(pattern: pattern, regexp: regexp); shared[key] = t; return t
        }

        private let lock = NSLock()   // checks may run on several threads

        func matches(_ tag: String?) -> Bool {
            guard regexp || tag == nil else { return tag == pattern }
            lock.lock(); defer { lock.unlock() }
            guard let tag else { return unknown }
            guard let regex else { return tag == pattern }
            if let hit = cache[tag] { return hit }
            let hit = regex.firstMatch(in: tag, range: NSRange(location: 0, length: (tag as NSString).length)) != nil
            cache[tag] = hit
            return hit
        }
    }

    /// What one token must be: text (or stem, when inflected) and word tag, tested
    /// per reading; the token matches when any reading does (as in LanguageTool).
    struct TokenTest {
        let matcher: Matcher
        let negate: Bool
        let caseSensitive: Bool
        let inflected: Bool
        let pos: PosTest?
        let posNegate: Bool
        let spaceBefore: Bool?

        func matches(_ token: Token) -> Bool {
            if let spaceBefore, token.spaceBefore != spaceBefore { return false }
            for r in token.readings where matches(token, r) { return true }
            if token.isLast { return matches(token, Reading(lemma: token.readings.first?.lemma, tag: "SENT_END")) }
            return false
        }

        func matches(_ token: Token, _ r: Reading) -> Bool {
            switch matcher {
            case .any: if negate { return false }
            default:
                let hit: Bool
                if inflected, let lemma = r.lemma { hit = matcher.matches(lemma, lower: lemma.lowercased(), caseSensitive: caseSensitive) }
                else { hit = matcher.matches(token.text, lower: token.lower, caseSensitive: caseSensitive) }
                if hit == negate { return false }
            }
            guard let pos else { return true }
            return pos.matches(r.tag) != posNegate
        }
    }

    struct Condition {
        enum Scope { case current, next, previous }
        let test: TokenTest
        let scope: Scope

        func matches(_ token: Token) -> Bool { test.matches(token) }
    }

    struct Element {
        let test: TokenTest
        let skip: Int          // -1 = any number
        let min: Int
        let max: Int           // -1 = any number
        let sentStart: Bool
        let exceptions: [Condition]
        let inMarker: Bool
        var matcher: Matcher { test.matcher }
        var negate: Bool { test.negate }

        func matches(_ tokens: [Token], _ i: Int) -> Bool {
            let token = tokens[i]
            if sentStart { return token.isSentenceStart }
            if token.isSentenceStart {
                // Only a tag test can match the virtual sentence start ("SENT_START|CC").
                guard case .any = test.matcher, !test.negate, let pos = test.pos, pos.matches("SENT_START") != test.posNegate else { return false }
            } else if !test.matches(token) {
                return false
            }
            for e in exceptions {
                switch e.scope {
                case .current: if e.matches(token) { return false }
                case .previous: if i > 0, e.matches(tokens[i - 1]) { return false }
                case .next: if i + 1 < tokens.count, e.matches(tokens[i + 1]) { return false }
                }
            }
            return true
        }
    }

    struct Pattern {
        let elements: [Element]

        /// Token span per element for the first match starting at `start`.
        func match(_ tokens: [Token], at start: Int) -> [Range<Int>]? {
            var spans = [Range<Int>](repeating: 0..<0, count: elements.count)
            return extend(tokens, 0, start, &spans) ? spans : nil
        }

        private func extend(_ tokens: [Token], _ e: Int, _ i: Int, _ spans: inout [Range<Int>]) -> Bool {
            if e == elements.count { return true }
            let el = elements[e]
            var available = 0
            let limit = el.max < 0 ? Int.max : el.max
            while available < limit, i + available < tokens.count, el.matches(tokens, i + available) { available += 1 }
            guard available >= el.min else { return false }
            for count in stride(from: available, through: el.min, by: -1) {
                spans[e] = i..<(i + count)
                var next = i + count
                if extend(tokens, e + 1, next, &spans) { return true }
                guard count > 0, el.skip != 0 else { continue }
                let maxSkip = el.skip < 0 ? Int.max : el.skip
                var skipped = 0
                while skipped < maxSkip, next < tokens.count {
                    // A skipped token must not hit the element's "next" exceptions.
                    if el.exceptions.contains(where: { $0.scope == .next && $0.matches(tokens[next]) }) { break }
                    next += 1; skipped += 1
                    if extend(tokens, e + 1, next, &spans) { return true }
                }
            }
            return false
        }
    }

    enum Part {
        case text(String)
        case ref(Int, MatchFormat?)
    }

    struct MatchFormat {
        let caseConversion: String?
        let replace: (LazyRegex, String)?
        var postag: String? = nil          // suggest this form of the word (`postag`)
        var postagRegexp = false
        var postagReplace: String? = nil
        var lemma: String? = nil           // `<match>word</match>`: forms of this word, not of the matched one
    }

    /// Word forms for suggestions: LanguageTool's EnglishSynthesizer over the
    /// tag dictionary, with a / an from the article rule.
    struct Synthesis {
        let tagger: Tagger
        let javaRules: JavaRules?
        private static let exceptions: Set<String> = ["ne'er", "e'er", "o'er", "ol'", "ma'am", "n't", "informations"]

        /// MatchState.toFinalString for a `<match postag=…>`; nil = no usable form.
        func forms(_ format: MatchFormat, _ matched: Token) -> [String]? {
            guard let pos = format.postag else { return format.lemma.map { [$0] } }
            // A static lemma replaces the word; the matched token still picks the tag.
            let token = format.lemma.map {
                Token(text: $0, lower: $0.lowercased(), range: matched.range, spaceBefore: false, readings: [Reading(lemma: $0, tag: pos)])
            } ?? matched
            var forms = Set<String>()
            if format.postagRegexp {
                var oneForm = false
                for r in token.readings where r.lemma == nil {
                    if r.tag == nil { forms.insert(token.text); oneForm = true }
                    else if r.tag == "SENT_START" || r.tag == "SENT_END" || r.tag == "PARA_END" {
                        if !oneForm { forms.insert(token.text) }
                        oneForm = true
                    } else { oneForm = false }
                }
                if !oneForm {
                    let target = targetTag(format, pos, matched, staticLemma: format.lemma != nil)
                    for r in token.readings { forms.formUnion(synthesize(r, pattern: target)) }
                }
                if forms.isEmpty { return nil }   // LanguageTool shows "(word)" here
            } else {
                for r in token.readings { forms.formUnion(synthesize(r, token.text, tag: pos)) }
            }
            return forms.sorted { $0.utf16.lexicographicallyPrecedes($1.utf16) }
        }

        /// MatchState.getTargetPosTag (no static lemma).
        private func targetTag(_ format: MatchFormat, _ pos: String, _ token: Token, staticLemma: Bool) -> String {
            let re = LazyRegex.make("^(?:\(pos))$", options: []).regex
            var tags = token.readings.compactMap(\.tag).filter { tag in re.map { Self.full($0, tag) } ?? false }
            var target = tags.last ?? pos
            if staticLemma {
                if let replace = format.postagReplace, !tags.isEmpty, let posRe = LazyRegex.make(pos, options: []).regex {
                    target = posRe.stringByReplacingMatches(in: target, range: NSRange(location: 0, length: (target as NSString).length), withTemplate: replace)
                }
                return target
            }
            if let replace = format.postagReplace, let posRe = LazyRegex.make(pos, options: []).regex {
                if tags.isEmpty { tags = [target] }
                target = tags.map {
                    posRe.stringByReplacingMatches(in: $0, range: NSRange(location: 0, length: ($0 as NSString).length), withTemplate: replace)
                }.joined(separator: "|")
            }
            return target
        }

        /// EnglishSynthesizer.synthesize(token, tag, regexp: true).
        private func synthesize(_ r: Reading, pattern: String) -> [String] {
            guard let lemma = r.lemma else { return [] }
            var my = pattern, det = ""
            if let end = pattern.range(of: "+INDT", options: .backwards), pattern.hasSuffix("+INDT") {
                my = String(pattern[..<end.lowerBound].dropLast())
                let a = aOrAn(lemma)
                det = a.firstIndex(of: " ").map { String(a[...$0]) } ?? ""
            } else if let end = pattern.range(of: "+DT", options: .backwards), pattern.hasSuffix("+DT") {
                my = String(pattern[..<end.lowerBound].dropLast())
                det = "the "
            }
            guard let re = LazyRegex.make("^(?:\(my))$", options: []).regex else { return [] }
            var cache: [String: Bool] = [:]
            return tagger.forms(lemma: lemma) { tag in
                if let hit = cache[tag] { return hit }
                let hit = Self.full(re, tag); cache[tag] = hit; return hit
            }.filter(Self.keep).map { det + $0 }
        }

        /// EnglishSynthesizer.synthesize(token, tag).
        private func synthesize(_ r: Reading, _ word: String, tag: String) -> [String] {
            if tag == "+DT" { return [aOrAn(word), "the " + Self.lowerFirstIfCapitalized(word)] }
            if tag == "+INDT" { return [aOrAn(word)] }
            guard let lemma = r.lemma else { return [] }
            return tagger.forms(lemma: lemma) { $0 == tag }.filter(Self.keep)
        }

        /// AvsAnRule.suggestAorAn.
        private func aOrAn(_ word: String) -> String {
            guard let javaRules else { return word }
            let token = Token(text: word, lower: word.lowercased(), range: NSRange(location: 0, length: (word as NSString).length), spaceBefore: false)
            switch javaRules.determiner(for: token) {
            case .a, .either: return "a " + Self.lowerFirstIfCapitalized(word)
            case .an: return "an " + Self.lowerFirstIfCapitalized(word)
            case .unknown: return word
            }
        }

        private static func keep(_ w: String) -> Bool { !w.hasPrefix("'") && !exceptions.contains(w) }
        private static func full(_ re: NSRegularExpression, _ s: String) -> Bool {
            re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil
        }
        private static func lowerFirstIfCapitalized(_ w: String) -> String {
            guard let f = w.first, f.isUppercase, w.dropFirst() == w.dropFirst().lowercased() else { return w }
            return f.lowercased() + w.dropFirst()
        }
    }

    var synthesis: Synthesis? { tagger.map { Synthesis(tagger: $0, javaRules: javaRules) } }

    struct Rule {
        let id: String
        let pattern: Pattern
        let antipatterns: [Pattern]
        let messageParts: [Part]
        let suggestions: [[Part]]
        /// PatternRuleMatcher.matchPreservesCase: false when a suggestion starts
        /// with a `<match>` and a `<match>` sets its own case.
        let preservesCase: Bool

        init(id: String, pattern: Pattern, antipatterns: [Pattern], messageParts: [Part], suggestions: [[Part]], preservesCase: Bool) {
            self.id = id; self.pattern = pattern; self.antipatterns = antipatterns
            self.messageParts = messageParts; self.suggestions = suggestions; self.preservesCase = preservesCase
        }

        init(_ el: XMLElement, id: String, groupAntipatterns: [XMLElement]) throws {
            self.id = id
            if el.attr("mark_from") != nil || el.attr("mark") != nil { throw Unsupported(reason: "marker offsets") }
            if !el.elements(forName: "filter").isEmpty { throw Unsupported(reason: "Java filter") }
            guard let p = el.elements(forName: "pattern").first else { throw Unsupported(reason: "regexp rule") }
            let caseSensitive = p.attr("case_sensitive") == "yes"
            pattern = try Self.pattern(p, caseSensitive: caseSensitive)
            antipatterns = try (groupAntipatterns + el.elements(forName: "antipattern")).map {
                try Self.pattern($0, caseSensitive: $0.attr("case_sensitive") == "yes")
            }
            var suggestions: [[Part]] = []
            var message: [Part] = []
            func preserves(_ list: ArraySlice<[Part]>) -> Bool {
                guard case .ref? = list.first?.first else { return true }
                return !list.joined().contains { if case .ref(_, let f) = $0 { return f?.caseConversion != nil }; return false }
            }
            if let m = el.elements(forName: "message").first {
                for node in m.children ?? [] {
                    if let s = node as? XMLElement, s.name == "suggestion" {
                        let parts = try Self.parts(s)
                        suggestions.append(parts)
                        message += [.text("“")] + parts + [.text("”")]
                    } else if let s = node as? XMLElement {
                        message += try Self.parts(s)
                    } else {
                        message += Self.textParts(node.stringValue ?? "")
                    }
                }
            }
            let inMessage = suggestions.count
            for s in el.elements(forName: "suggestion") { suggestions.append(try Self.parts(s)) }
            self.messageParts = message
            self.suggestions = suggestions
            preservesCase = preserves(suggestions[..<inMessage]) && preserves(suggestions[inMessage...])
        }

        static func pattern(_ p: XMLElement, caseSensitive: Bool) throws -> Pattern {
            var elements: [Element] = []
            for node in p.children ?? [] {
                guard let child = node as? XMLElement else { continue }
                switch child.name {
                case "token": elements.append(try element(child, caseSensitive: caseSensitive, inMarker: false))
                case "marker":
                    for t in child.elements(forName: "token") { elements.append(try element(t, caseSensitive: caseSensitive, inMarker: true)) }
                    if child.children?.contains(where: { ($0 as? XMLElement)?.name != "token" && $0.kind == .element }) == true {
                        throw Unsupported(reason: "and / or / unify")
                    }
                default: throw Unsupported(reason: child.name == "and" || child.name == "or" || child.name == "unify" ? "and / or / unify" : "other")
                }
            }
            guard !elements.isEmpty else { throw Unsupported(reason: "other") }
            return Pattern(elements: elements)
        }

        private static func element(_ t: XMLElement, caseSensitive: Bool, inMarker: Bool) throws -> Element {
            let sentStart = t.attr("postag") == "SENT_START" && t.attr("postag_regexp") != "yes" && t.attr("negate_pos") != "yes"
            let cs = t.attr("case_sensitive").map { $0 == "yes" } ?? caseSensitive
            var exceptions: [Condition] = []
            for e in t.elements(forName: "exception") {
                let scope: Condition.Scope = e.attr("scope") == "next" ? .next : e.attr("scope") == "previous" ? .previous : .current
                exceptions.append(Condition(test: try test(e, caseSensitive: e.attr("case_sensitive").map { $0 == "yes" } ?? cs), scope: scope))
            }
            if t.elements(forName: "match").count > 0 { throw Unsupported(reason: "token refers back") }
            return Element(test: try test(t, caseSensitive: cs),
                           skip: Int(t.attr("skip") ?? "0") ?? 0, min: Int(t.attr("min") ?? "1") ?? 1, max: Int(t.attr("max") ?? "1") ?? 1,
                           sentStart: sentStart, exceptions: exceptions, inMarker: inMarker)
        }

        private static func test(_ t: XMLElement, caseSensitive: Bool) throws -> TokenTest {
            if t.attr("chunk") != nil || t.attr("chunk_re") != nil { throw Unsupported(reason: "phrase chunks") }
            return TokenTest(matcher: try matcher(t, caseSensitive: caseSensitive), negate: t.attr("negate") == "yes",
                             caseSensitive: caseSensitive, inflected: t.attr("inflected") == "yes",
                             pos: t.attr("postag").map { PosTest.make($0, regexp: t.attr("postag_regexp") == "yes") },
                             posNegate: t.attr("negate_pos") == "yes", spaceBefore: t.attr("spacebefore").map { $0 == "yes" })
        }

        static func matcher(_ t: XMLElement, caseSensitive: Bool) throws -> Matcher {
            let text = (t.children ?? []).filter { $0.kind == .text }.map { $0.stringValue ?? "" }.joined()
                .replacingOccurrences(of: LanguageToolRules.keptSpace, with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { return .any }
            guard t.attr("regexp") == "yes" else { return .text(text, lower: text.lowercased()) }
            if let set = wordList(text) { return .words(Set(caseSensitive ? set : set.map { $0.lowercased() })) }
            return .regex(LazyRegex.make("(?:\(caseSensitive ? text : Self.simpleFolding(text)))$", options: caseSensitive ? [] : [.caseInsensitive]))
        }

        /// The words a regex can match when that set is finite and small
        /// ("who(se)?|an?|organi[sz]e" → who, whose, a, an, organise, organize);
        /// nil when it uses anything else (".", "*", "+", "\\w", "{n}", anchors).
        static func wordList(_ pattern: String) -> [String]? {
            let chars = Array(pattern)
            var i = 0
            let limit = 2000
            func alt() -> [String]? {
                guard var out = seq() else { return nil }
                while i < chars.count, chars[i] == "|" {
                    i += 1
                    guard let more = seq() else { return nil }
                    out += more
                    if out.count > limit { return nil }
                }
                return out
            }
            func seq() -> [String]? {
                var out = [""]
                while i < chars.count, chars[i] != "|", chars[i] != ")" {
                    guard var piece = atom() else { return nil }
                    if i < chars.count, chars[i] == "?" { i += 1; piece.append("") }
                    out = out.flatMap { a in piece.map { a + $0 } }
                    if out.count > limit { return nil }
                }
                return out
            }
            func atom() -> [String]? {
                let c = chars[i]
                switch c {
                case "(":
                    i += 1
                    if i + 1 < chars.count, chars[i] == "?", chars[i + 1] == ":" { i += 2 }
                    guard let inner = alt(), i < chars.count, chars[i] == ")" else { return nil }
                    i += 1
                    return inner
                case "[":
                    i += 1
                    var set: [String] = []
                    while i < chars.count, chars[i] != "]" {
                        let x = chars[i]
                        guard x.isLetter || x.isNumber || x == "'" || x == "’" else { return nil }
                        set.append(String(x)); i += 1
                    }
                    guard i < chars.count, !set.isEmpty else { return nil }
                    i += 1
                    return set
                case "\\":
                    guard i + 1 < chars.count, ".-'’ ".contains(chars[i + 1]) else { return nil }
                    i += 2
                    return [String(chars[i - 1])]
                default:
                    guard !".^$*+?()[]{}|\\".contains(c), !c.isWhitespace || c == " " else { return nil }
                    i += 1
                    return [String(c)]
                }
            }
            guard let out = alt(), i == chars.count, !out.contains("") else { return nil }
            return out
        }

        /// ICU folds "ﬀ" to "ff" and "ß" to "ss" when ignoring case; Java does not.
        /// Such letters (outside [...] classes) are matched exactly: "(?-i:ﬀ)".
        static func simpleFolding(_ pattern: String) -> String {
            var out = "", inClass = false, escaped = false
            for c in pattern {
                defer { escaped = !escaped && c == "\\" }
                if !escaped && c == "[" { inClass = true } else if !escaped && c == "]" { inClass = false }
                let s = String(c)
                if !escaped, !inClass, c.isLetter, s.uppercased().count > 1 || s.lowercased().count > 1 { out += "(?-i:\(s))" } else { out += s }
            }
            return out
        }

        private static func textParts(_ s: String) -> [Part] {
            var out: [Part] = []
            var rest = Substring(s.replacingOccurrences(of: LanguageToolRules.keptSpace, with: " "))
            while let r = rest.range(of: #"\\\d+"#, options: .regularExpression) {
                if r.lowerBound > rest.startIndex { out.append(.text(String(rest[..<r.lowerBound]))) }
                out.append(.ref(Int(rest[r].dropFirst())!, nil))
                rest = rest[r.upperBound...]
            }
            if !rest.isEmpty { out.append(.text(String(rest))) }
            return out
        }

        private static func parts(_ el: XMLElement) throws -> [Part] {
            var out: [Part] = []
            for node in el.children ?? [] {
                if let m = node as? XMLElement {
                    if m.name == "match" {
                        var replace: (LazyRegex, String)?
                        if let pattern = m.attr("regexp_match") {
                            guard (try? NSRegularExpression(pattern: pattern)) != nil else { throw Unsupported(reason: "regex syntax") }
                            replace = (LazyRegex.make(pattern, options: []), m.attr("regexp_replace") ?? "")
                        }
                        if let p = m.attr("postag"), m.attr("postag_regexp") == "yes", (try? NSRegularExpression(pattern: p)) == nil {
                            throw Unsupported(reason: "regex syntax")
                        }
                        if m.attr("include_skipped") != nil { throw Unsupported(reason: "include skipped tokens") }
                        let lemma = (m.stringValue ?? "").replacingOccurrences(of: LanguageToolRules.keptSpace, with: "")
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        out.append(.ref(Int(m.attr("no") ?? "1") ?? 1, MatchFormat(
                            caseConversion: m.attr("case_conversion"), replace: replace, postag: m.attr("postag"),
                            postagRegexp: m.attr("postag_regexp") == "yes" || !lemma.isEmpty,   // Match.setLemmaString
                            postagReplace: m.attr("postag_replace"), lemma: lemma.isEmpty ? nil : lemma)))
                    } else {
                        out += try parts(m)
                    }
                } else {
                    out += textParts(node.stringValue ?? "")
                }
            }
            return out
        }

        func matches(in tokens: [Token], text: String, synthesis: Synthesis? = nil) -> [Match] {
            var immuneCache: Set<Int>?
            func immune() -> Set<Int> {
                if let immuneCache { return immuneCache }
                var set = Set<Int>()
                for anti in antipatterns { for start in tokens.indices { anti.match(tokens, at: start).map { for s in $0 { set.formUnion(s) } } } }
                immuneCache = set
                return set
            }
            var out: [Match] = []
            var start = 0
            while start < tokens.count {
                guard let spans = pattern.match(tokens, at: start) else { start += 1; continue }
                let all = spans.flatMap { Array($0) }
                let marked = zip(pattern.elements, spans).filter(\.0.inMarker).flatMap { Array($0.1) }
                let shown = (marked.isEmpty ? all : marked).filter { !tokens[$0].isSentenceStart }
                let blocked = antipatterns.isEmpty ? false : { let im = immune(); return all.contains(where: im.contains) }()
                if let first = shown.min(), let last = shown.max(), !blocked {
                    let ns = text as NSString
                    let range = NSRange(location: tokens[first].range.location,
                                        length: NSMaxRange(tokens[last].range) - tokens[first].range.location)
                    let original = ns.substring(with: range)
                    // PatternRuleMatcher / RuleMatch: suggestion case follows the matched words.
                    var lead = first
                    let input = (lead...(all.max() ?? last)).filter { !tokens[$0].isSentenceStart }.map { tokens[$0].text }
                    var startsUpper = Self.startsUpper(tokens[lead].text) && preservesCase
                    if tokens[lead].isSentenceStart, lead + 1 < tokens.count { lead += 1; startsUpper = Self.startsUpper(tokens[lead].text) }
                    let allUpper = !input.isEmpty && input.allSatisfy { $0 == $0.uppercased() } && preservesCase
                        && (input[0].replacingOccurrences(of: "'", with: "").count > 1 || input.count > 1)
                    var fixes: [String] = []
                    for var fix in suggestions.flatMap({ render($0, spans, tokens, text, synthesis) }) {
                        if allUpper && !(Self.isMixedCase(fix) && !fix.contains(" ")) {
                            if original != fix.uppercased() { fix = fix.uppercased() }
                        } else if startsUpper, let f = fix.first {
                            fix = f.uppercased() + fix.dropFirst()
                        }
                        if !fix.isEmpty && fix != original && !fixes.contains(fix) { fixes.append(fix) }
                    }
                    let message = render(messageParts, spans, tokens, text, synthesis, joinForms: "”, “").first ?? ""
                    out.append(Match(ruleID: id, range: range, message: message, suggestions: fixes))
                }
                start = max((all.max() ?? start) + 1, start + 1)
            }
            return out
        }

        /// Each `<match>` with several word forms gives one text per form (several
        /// forms in one suggestion: every combination); `joinForms` keeps one text.
        private func render(_ parts: [Part], _ spans: [Range<Int>], _ tokens: [Token], _ text: String,
                            _ synthesis: Synthesis?, joinForms: String? = nil) -> [String] {
            var outs = [""]
            var afterEmpty = false
            for part in parts {
                switch part {
                case .text(var s):
                    // PatternRuleMatcher.concatWithoutExtraSpace after a token that matched nothing.
                    if afterEmpty, s.first.map({ " ,:;.!?".contains($0) || $0.isWhitespace }) == true {
                        if outs.allSatisfy({ $0.hasSuffix(" ") }) { outs = outs.map { String($0.dropLast()) } }
                        else if outs.allSatisfy(\.isEmpty), s.hasPrefix(" ") { s.removeFirst() }
                    }
                    afterEmpty = false
                    outs = outs.map { $0 + s }
                case .ref(let n, let format):
                    guard n >= 1, n <= spans.count else { return [] }
                    let span = spans[n - 1]
                    afterEmpty = span.isEmpty
                    guard let first = span.first, let last = span.last else { continue }
                    if let format, format.postag != nil || format.lemma != nil {
                        guard let forms = synthesis?.forms(format, tokens[first]), !forms.isEmpty else { return [] }
                        let cased = forms.map { Self.convertCase(format.caseConversion, $0, sample: tokens[first].text) }
                        let values = joinForms.map { [cased.joined(separator: $0)] } ?? cased
                        outs = outs.flatMap { o in values.map { o + $0 } }
                        continue
                    }
                    let ns = text as NSString
                    var value = ns.substring(with: NSRange(location: tokens[first].range.location,
                                                           length: NSMaxRange(tokens[last].range) - tokens[first].range.location))
                    if let (lazy, template) = format?.replace, let re = lazy.regex {
                        value = re.stringByReplacingMatches(in: value, range: NSRange(location: 0, length: (value as NSString).length),
                                                            withTemplate: template.replacingOccurrences(of: #"\\(\d)"#, with: "\\$$1", options: .regularExpression))
                    }
                    value = Self.convertCase(format?.caseConversion, value, sample: value)
                    outs = outs.map { $0 + value }
                }
            }
            return outs.map { $0.trimmingCharacters(in: .whitespaces) }
        }

        /// CaseConversionHelper.convertCase.
        static func convertCase(_ conversion: String?, _ value: String, sample: String) -> String {
            switch conversion {
            case "startupper": return value.prefix(1).uppercased() + value.dropFirst()
            case "startlower": return value.prefix(1).lowercased() + value.dropFirst()
            case "allupper": return value.uppercased()
            case "alllower": return value.lowercased()
            case "firstupper": let l = value.lowercased(); return l.prefix(1).uppercased() + l.dropFirst()
            case "preserve":
                guard sample.first?.isUppercase == true else { return value }
                let letters = sample.filter(\.isLetter)
                return letters == letters.uppercased() ? value.uppercased() : value.prefix(1).uppercased() + value.dropFirst()
            default: return value
            }
        }

        static func startsUpper(_ s: String) -> Bool { s.first?.isUppercase == true }

        /// StringTools.isMixedCase: "iPhone", not "phone", "Phone" or "PHONE".
        static func isMixedCase(_ s: String) -> Bool {
            s != s.lowercased() && s != s.uppercased() && !(startsUpper(s) && s.dropFirst() == s.dropFirst().lowercased())
        }
    }
}

private extension XMLElement {
    func attr(_ name: String) -> String? { attribute(forName: name)?.stringValue }
}
