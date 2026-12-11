// Compiled rule data: LanguageTool's grammar.xml / style.xml rules as Loki
// loads them, written once at build time and read back without an XML parse.
// Parsing the 8 MB XML at launch costs 0.8 s and leaves about 30 MB of heap
// behind; reading this format does neither. Still LanguageTool's rules
// (LGPL 2.1 or later), only stored differently.
//
// Layout: "LTRC" + version, a string table (each distinct string once, shared
// on load), the skipped-rule counts, then the rules. Integers are LEB128.
import Foundation

extension LanguageToolRules {
    private static let ruleDataMagic: [UInt8] = Array("LTRC".utf8)
    private static let ruleDataVersion = 4

    /// Writes the loaded rules in the compiled format.
    func writeCompiled(to url: URL) throws {
        var w = RuleDataWriter()
        w.int(skipped.count)
        for (k, v) in skipped.sorted(by: { $0.key < $1.key }) { w.string(k); w.int(v) }
        w.int(rules.count)
        for r in rules { w.rule(r) }
        try w.finish(magic: Self.ruleDataMagic, version: Self.ruleDataVersion).write(to: url)
    }

    /// Reads rules written by `writeCompiled(to:)`.
    convenience init(compiled url: URL) throws {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        let (rules, skipped) = try data.withUnsafeBytes { raw -> ([Rule], [String: Int]) in
            var r = try RuleDataReader(raw, magic: Self.ruleDataMagic, version: Self.ruleDataVersion)
            var skipped: [String: Int] = [:]
            for _ in 0..<r.int() { let k = r.string(); skipped[k] = r.int() }
            let rules = (0..<r.int()).map { _ in r.rule() }
            guard r.ok else { throw Unsupported(reason: "corrupt rule data") }
            return (rules, skipped)
        }
        self.init(rules: rules, skipped: skipped)
    }
}

extension LanguageToolRules.Disambiguator {
    private static let magic: [UInt8] = Array("LTDC".utf8)

    func writeCompiled(to url: URL) throws {
        var w = RuleDataWriter()
        w.int(skipped.count)
        for (k, v) in skipped.sorted(by: { $0.key < $1.key }) { w.string(k); w.int(v) }
        w.int(rules.count)
        for r in rules {
            w.string(r.id); w.pattern(r.pattern)
            w.int(r.antipatterns.count); for a in r.antipatterns { w.pattern(a) }
            w.int(r.action.rawValue); w.optString(r.pos)
            w.int(r.wds.count); for d in r.wds { w.optString(d.token); w.optString(d.lemma); w.optString(d.pos) }
        }
        try w.finish(magic: Self.magic, version: 1).write(to: url)
    }

    convenience init(compiled url: URL) throws {
        typealias L = LanguageToolRules
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        let (rules, skipped) = try data.withUnsafeBytes { raw -> ([DRule], [String: Int]) in
            var r = try RuleDataReader(raw, magic: Self.magic, version: 1)
            var skipped: [String: Int] = [:]
            for _ in 0..<r.int() { let k = r.string(); skipped[k] = r.int() }
            let rules = (0..<r.int()).map { _ -> DRule in
                let id = r.string(), p = r.pattern()
                let anti = (0..<r.int()).map { _ in r.pattern() }
                let action = Action(rawValue: r.int()) ?? .replace
                let pos = r.optString()
                let wds = (0..<r.int()).map { _ in Wd(token: r.optString(), lemma: r.optString(), pos: r.optString()) }
                return DRule(id: id, pattern: p, antipatterns: anti, action: action, pos: pos,
                             posTest: pos.map { L.PosTest.make($0, regexp: true) }, wds: wds,
                             filterTests: p.elements.map { $0.test.pos.map { L.PosTest.make($0.pattern, regexp: true) } },
                             examples: [])
            }
            guard r.ok else { throw L.Unsupported(reason: "corrupt rule data") }
            return (rules, skipped)
        }
        self.init(rules: rules, skipped: skipped)
    }
}

private struct RuleDataWriter {
    typealias L = LanguageToolRules
    private var body: [UInt8] = []
    private var index: [String: Int] = [:]
    private var table: [String] = []

    mutating func int(_ v: Int) {
        var u = UInt64(v)
        repeat {
            var b = UInt8(u & 0x7F); u >>= 7
            if u != 0 { b |= 0x80 }
            body.append(b)
        } while u != 0
    }
    mutating func bool(_ b: Bool) { body.append(b ? 1 : 0) }
    mutating func optBool(_ b: Bool?) { body.append(b == nil ? 2 : (b! ? 1 : 0)) }
    mutating func string(_ s: String) {
        if let i = index[s] { int(i); return }
        index[s] = table.count; int(table.count); table.append(s)
    }
    mutating func optString(_ s: String?) { if let s { bool(true); string(s) } else { bool(false) } }

    mutating func rule(_ r: L.Rule) {
        string(r.id)
        pattern(r.pattern)
        int(r.antipatterns.count); for a in r.antipatterns { pattern(a) }
        parts(r.messageParts)
        int(r.suggestions.count); for s in r.suggestions { parts(s) }
        bool(r.preservesCase)
    }
    mutating func pattern(_ p: L.Pattern) { int(p.elements.count); for e in p.elements { element(e) } }
    mutating func element(_ e: L.Element) {
        test(e.test)
        int(e.skip + 1); int(e.min); int(e.max + 1)
        bool(e.sentStart); bool(e.inMarker)
        int(e.exceptions.count)
        for c in e.exceptions {
            test(c.test)
            int(c.scope == .current ? 0 : c.scope == .next ? 1 : 2)
        }
    }
    mutating func test(_ t: L.TokenTest) {
        switch t.matcher {
        case .any: int(0)
        case .text(let s, _): int(1); string(s)
        case .words(let set): int(2); int(set.count); for w in set.sorted() { string(w) }
        case .regex(let r): int(3); string(r.pattern); int(Int(r.options.rawValue))
        }
        bool(t.negate); bool(t.caseSensitive); bool(t.inflected); bool(t.posNegate); optBool(t.spaceBefore)
        if let pos = t.pos { bool(true); string(pos.pattern); bool(pos.regexp) } else { bool(false) }
    }
    mutating func parts(_ ps: [L.Part]) {
        int(ps.count)
        for p in ps {
            switch p {
            case .text(let s): int(0); string(s)
            case .ref(let n, let f):
                int(1); int(n)
                if let f {
                    bool(true); optString(f.caseConversion)
                    if let (re, template) = f.replace { bool(true); string(re.pattern); string(template) } else { bool(false) }
                    optString(f.postag); bool(f.postagRegexp); optString(f.postagReplace); optString(f.lemma)
                } else { bool(false) }
            }
        }
    }

    func finish(magic: [UInt8], version: Int) -> Data {
        var head = RuleDataWriter()
        head.int(version)
        head.int(table.count)
        for s in table { let u = Array(s.utf8); head.int(u.count); head.body += u }
        return Data(magic + head.body + body)
    }
}

private struct RuleDataReader {
    typealias L = LanguageToolRules
    private let raw: UnsafeRawBufferPointer
    private var o: Int
    private var table: [String] = []
    private(set) var ok = true

    init(_ raw: UnsafeRawBufferPointer, magic: [UInt8], version: Int) throws {
        self.raw = raw
        o = magic.count
        guard raw.count > magic.count, Array(raw[0..<magic.count]) == magic else { throw L.Unsupported(reason: "not rule data") }
        guard int() == version else { throw L.Unsupported(reason: "rule data version") }
        let n = int()
        table.reserveCapacity(n)
        for _ in 0..<n {
            let len = int()
            guard o + len <= raw.count else { ok = false; break }
            table.append(String(decoding: UnsafeRawBufferPointer(rebasing: raw[o..<(o + len)]), as: UTF8.self))
            o += len
        }
    }

    mutating func int() -> Int {
        var v: UInt64 = 0, shift: UInt64 = 0
        while o < raw.count {
            let b = raw[o]; o += 1
            v |= UInt64(b & 0x7F) << shift
            if b & 0x80 == 0 { return Int(v) }
            shift += 7
        }
        ok = false; return 0
    }
    mutating func bool() -> Bool { guard o < raw.count else { ok = false; return false }; defer { o += 1 }; return raw[o] == 1 }
    mutating func optBool() -> Bool? { guard o < raw.count else { ok = false; return nil }; defer { o += 1 }; return raw[o] == 2 ? nil : raw[o] == 1 }
    mutating func string() -> String { let i = int(); guard i < table.count else { ok = false; return "" }; return table[i] }
    mutating func optString() -> String? { bool() ? string() : nil }

    mutating func rule() -> L.Rule {
        let id = string()
        let p = pattern()
        let anti = (0..<int()).map { _ in pattern() }
        let message = parts()
        let suggestions = (0..<int()).map { _ in parts() }
        return L.Rule(id: id, pattern: p, antipatterns: anti, messageParts: message, suggestions: suggestions, preservesCase: bool())
    }
    mutating func pattern() -> L.Pattern { L.Pattern(elements: (0..<int()).map { _ in element() }) }
    mutating func element() -> L.Element {
        let t = test()
        let skip = int() - 1, min = int(), max = int() - 1
        let sentStart = bool(), inMarker = bool()
        let exceptions = (0..<int()).map { _ -> L.Condition in
            let t = test()
            let s = int()
            return L.Condition(test: t, scope: s == 0 ? .current : s == 1 ? .next : .previous)
        }
        return L.Element(test: t, skip: skip, min: min, max: max, sentStart: sentStart, exceptions: exceptions, inMarker: inMarker)
    }
    mutating func test() -> L.TokenTest {
        let matcher: L.Matcher
        switch int() {
        case 1: let s = string(); matcher = .text(s, lower: s.lowercased())
        case 2: matcher = .words(Set((0..<int()).map { _ in string() }))
        case 3: let p = string(); matcher = .regex(L.LazyRegex.make(p, options: NSRegularExpression.Options(rawValue: UInt(int()))))
        default: matcher = .any
        }
        let negate = bool(), cs = bool(), inflected = bool(), posNegate = bool(), spaceBefore = optBool()
        let pos = bool() ? { let p = string(); return L.PosTest.make(p, regexp: bool()) }() : nil
        return L.TokenTest(matcher: matcher, negate: negate, caseSensitive: cs, inflected: inflected, pos: pos, posNegate: posNegate, spaceBefore: spaceBefore)
    }
    mutating func parts() -> [L.Part] {
        (0..<int()).map { _ -> L.Part in
            if int() == 0 { return .text(string()) }
            let n = int()
            guard bool() else { return .ref(n, nil) }
            let cc = optString()
            let replace: (L.LazyRegex, String)? = bool() ? { let p = string(); return (L.LazyRegex.make(p, options: []), string()) }() : nil
            let postag = optString(), regexp = bool(), postagReplace = optString(), lemma = optString()
            return .ref(n, L.MatchFormat(caseConversion: cc, replace: replace, postag: postag, postagRegexp: regexp,
                                         postagReplace: postagReplace, lemma: lemma))
        }
    }
}
