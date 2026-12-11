// Phase 2 of the native grammar rules (ai_docs/grammar-rules-plan.md): word
// tags and stems for LanguageTool's English rules. Ports EnglishTagger and the
// rule-based disambiguator (disambiguation.xml) from LanguageTool,
// Copyright (C) Daniel Naber and the LanguageTool contributors, LGPL 2.1 or
// later. The tag dictionary (english.dict, exported to text) and the
// disambiguation rules are LanguageTool data, shipped unchanged.
import Foundation

extension LanguageToolRules {
    /// Word → readings (stem + Penn tag), from LanguageTool's English dictionary.
    final class Tagger: @unchecked Sendable {
        // One packed blob, words sorted by UTF-8 bytes, looked up by binary search.
        // Layout: header (8 x UInt32: magic, words, word bytes, readings, lemmas,
        // lemma bytes, tag bytes, word forms), then UInt32 arrays word offsets,
        // reading starts, reading lemmas (`sameAsWord` = the word itself), lemma
        // offsets, word forms ((word, reading) pairs sorted by lemma, for
        // suggestions); then UInt8 arrays reading tags, word bytes, lemma bytes,
        // tags ("\n"-joined).
        // Shipped prebuilt and memory-mapped, so loading allocates nearly nothing.
        private let blob: Data
        private let tags: [String]
        private let n: (words: Int, wordBytes: Int, readings: Int, lemmas: Int, lemmaBytes: Int, tagBytes: Int, forms: Int)
        private static let magic: UInt32 = 0x4C54_5447   // "LTTG"
        private static let sameAsWord = UInt32.max
        var tagSet: Set<String> { Set(tags) }

        /// Prebuilt blob (`write(to:)`), memory-mapped.
        convenience init(packed url: URL) throws {
            try self.init(blob: Data(contentsOf: url, options: .alwaysMapped))
        }

        /// From LanguageTool's text exports: `dictionary` (english.dict) "lemma+word+tag"
        /// lines; `synthesis` (english_synth.dict) "word+lemma|tag" lines, the forms
        /// suggestions may use; `added` / `removed` / `doNotSynthesize`: "word\tlemma\ttag".
        convenience init(dictionary: URL, synthesis: URL? = nil, added: URL? = nil, removed: URL? = nil, doNotSynthesize: URL? = nil) throws {
            try self.init(blob: try autoreleasepool {
                try Self.pack(dictionary: dictionary, synthesis: synthesis, added: added, removed: removed, doNotSynthesize: doNotSynthesize)
            })
        }

        func write(to url: URL) throws { try blob.write(to: url) }

        private init(blob: Data) throws {
            self.blob = blob
            let h = blob.withUnsafeBytes { raw in (0..<8).map { raw.load(fromByteOffset: $0 * 4, as: UInt32.self) } }
            guard h[0] == Self.magic else { throw Unsupported(reason: "not a tag dictionary") }
            n = (Int(h[1]), Int(h[2]), Int(h[3]), Int(h[4]), Int(h[5]), Int(h[6]), Int(h[7]))
            let tagStart = blob.count - n.tagBytes
            tags = String(decoding: blob[tagStart...], as: UTF8.self).split(separator: "\n").map(String.init)
        }

        private static func pack(dictionary: URL, synthesis: URL?, added: URL?, removed: URL?, doNotSynthesize: URL?) throws -> Data {
            var words: [String: [(lemma: String, tag: String)]] = [:]
            let text = try String(contentsOf: dictionary, encoding: .utf8)
            for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
                let f = line.split(separator: "+", maxSplits: 2, omittingEmptySubsequences: false)
                guard f.count == 3, !f[1].isEmpty else { continue }
                words[String(f[1]), default: []].append((String(f[0]), String(f[2])))
            }
            func manual(_ url: URL?) throws -> [(String, String, String)] {
                guard let url else { return [] }
                return try String(contentsOf: url, encoding: .utf8).split(separator: "\n").compactMap { line in
                    guard !line.hasPrefix("#") else { return nil }
                    let f = line.split(separator: "\t").map { $0.trimmingCharacters(in: .whitespaces) }
                    return f.count >= 3 ? (f[0], f[1], f[2]) : nil
                }
            }
            for (w, l, t) in try manual(added) where !(words[w]?.contains { $0 == (l, t) } ?? false) { words[w, default: []].append((l, t)) }
            for (w, l, t) in try manual(removed) { words[w]?.removeAll { $0 == (l, t) } }
            // BaseSynthesizer.lookup: synthesis dictionary + added - removed - do-not-synthesize.
            var synth = Set<String>()
            if let synthesis {
                for line in try String(contentsOf: synthesis, encoding: .utf8).split(separator: "\n") {
                    guard let plus = line.firstIndex(of: "+"), let bar = line.lastIndex(of: "|"), plus < bar else { continue }
                    synth.insert("\(line[..<plus])\t\(line[line.index(after: plus)..<bar])\t\(line[line.index(after: bar)...])")
                }
                for (w, l, t) in try manual(added) { synth.insert("\(w)\t\(l)\t\(t)") }
                for (w, l, t) in try manual(removed) + manual(doNotSynthesize) { synth.remove("\(w)\t\(l)\t\(t)") }
            }
            var forms: [(lemma: [UInt8], word: UInt32, reading: UInt32)] = []

            var keyBytes: [UInt8] = [], keyOffsets: [UInt32] = [0], readingStart: [UInt32] = [0]
            var readingTag: [UInt8] = [], readingLemma: [UInt32] = [], lemmaBytes: [UInt8] = [], lemmaOffsets: [UInt32] = [0]
            var tags: [String] = [], tagIndex: [String: UInt8] = [:], lemmaIndex: [String: UInt32] = [:]
            for word in words.keys.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) {
                let rs = words[word]!
                guard !rs.isEmpty else { continue }
                keyBytes += word.utf8; keyOffsets.append(UInt32(keyBytes.count))
                for r in rs {
                    if synth.contains("\(word)\t\(r.lemma)\t\(r.tag)") {
                        forms.append((Array(r.lemma.utf8), UInt32(keyOffsets.count - 2), UInt32(readingTag.count)))
                    }
                    readingTag.append(tagIndex[r.tag] ?? { let i = UInt8(tags.count); tags.append(r.tag); tagIndex[r.tag] = i; return i }())
                    if r.lemma == word { readingLemma.append(sameAsWord); continue }
                    readingLemma.append(lemmaIndex[r.lemma] ?? {
                        let i = UInt32(lemmaOffsets.count - 1)
                        lemmaBytes += r.lemma.utf8; lemmaOffsets.append(UInt32(lemmaBytes.count)); lemmaIndex[r.lemma] = i
                        return i
                    }())
                }
                readingStart.append(UInt32(readingTag.count))
            }
            forms.sort { $0.lemma.lexicographicallyPrecedes($1.lemma) }
            let tagData = Array(tags.joined(separator: "\n").utf8)
            var out = Data()
            func put(_ a: [UInt32]) { a.withUnsafeBytes { out.append(contentsOf: $0) } }
            put([magic, UInt32(keyOffsets.count - 1), UInt32(keyBytes.count), UInt32(readingTag.count),
                 UInt32(lemmaOffsets.count - 1), UInt32(lemmaBytes.count), UInt32(tagData.count), UInt32(forms.count)])
            put(keyOffsets); put(readingStart); put(readingLemma); put(lemmaOffsets); put(forms.flatMap { [$0.word, $0.reading] })
            out.append(contentsOf: readingTag); out.append(contentsOf: keyBytes); out.append(contentsOf: lemmaBytes); out.append(contentsOf: tagData)
            return out
        }

        private struct Arrays {
            let keyOffsets, readingStart, readingLemma, lemmaOffsets, forms: UnsafeBufferPointer<UInt32>
            let readingTag, keyBytes, lemmaBytes: UnsafeBufferPointer<UInt8>
            func word(_ w: Int) -> Slice<UnsafeBufferPointer<UInt8>> { keyBytes[Int(keyOffsets[w])..<Int(keyOffsets[w + 1])] }
            func lemma(_ w: Int, _ r: Int) -> Slice<UnsafeBufferPointer<UInt8>> {
                let l = Int(readingLemma[r])
                return l == Int(Tagger.sameAsWord) ? word(w) : lemmaBytes[Int(lemmaOffsets[l])..<Int(lemmaOffsets[l + 1])]
            }
        }

        private func withArrays<T>(_ body: (Arrays) -> T) -> T {
            blob.withUnsafeBytes { raw in
                var o = 32
                func u32(_ count: Int) -> UnsafeBufferPointer<UInt32> {
                    defer { o += count * 4 }
                    return UnsafeBufferPointer(start: (raw.baseAddress! + o).assumingMemoryBound(to: UInt32.self), count: count)
                }
                func u8(_ count: Int) -> UnsafeBufferPointer<UInt8> {
                    defer { o += count }
                    return UnsafeBufferPointer(start: (raw.baseAddress! + o).assumingMemoryBound(to: UInt8.self), count: count)
                }
                let keyOffsets = u32(n.words + 1), readingStart = u32(n.words + 1), readingLemma = u32(n.readings)
                let lemmaOffsets = u32(n.lemmas + 1), forms = u32(n.forms * 2)
                return body(Arrays(keyOffsets: keyOffsets, readingStart: readingStart, readingLemma: readingLemma, lemmaOffsets: lemmaOffsets,
                                   forms: forms, readingTag: u8(n.readings), keyBytes: u8(n.wordBytes), lemmaBytes: u8(n.lemmaBytes)))
            }
        }

        private func lookup(_ word: String) -> [Reading] {
            let q = Array(word.utf8)
            return withArrays { a in
                var lo = 0, hi = n.words
                while lo < hi {
                    let mid = (lo + hi) / 2
                    let key = a.word(mid)
                    if key.lexicographicallyPrecedes(q) { lo = mid + 1 }
                    else if q.lexicographicallyPrecedes(key) { hi = mid }
                    else {
                        return (Int(a.readingStart[mid])..<Int(a.readingStart[mid + 1])).map { k in
                            let l = a.readingLemma[k]
                            let lemma = l == Self.sameAsWord ? word : String(decoding: a.lemma(mid, k), as: UTF8.self)
                            return Reading(lemma: lemma, tag: tags[Int(a.readingTag[k])])
                        }
                    }
                }
                return []
            }
        }

        /// BaseSynthesizer.lookup for every tag `accept` takes: the words with
        /// this lemma and tag, as the synthesis dictionary has them.
        func forms(lemma: String, tag accept: (String) -> Bool) -> [String] {
            let q = Array(lemma.utf8)
            return withArrays { a in
                var lo = 0, hi = n.forms
                while lo < hi {
                    let mid = (lo + hi) / 2
                    if a.lemma(Int(a.forms[mid * 2]), Int(a.forms[mid * 2 + 1])).lexicographicallyPrecedes(q) { lo = mid + 1 } else { hi = mid }
                }
                var out: [String] = []
                var i = lo
                while i < n.forms {
                    let w = Int(a.forms[i * 2]), r = Int(a.forms[i * 2 + 1])
                    guard a.lemma(w, r).elementsEqual(q) else { break }
                    if accept(tags[Int(a.readingTag[r])]) { out.append(String(decoding: a.word(w), as: UTF8.self)) }
                    i += 1
                }
                return out
            }
        }

        /// EnglishTagger.tag: the word as written, then lowercase (unless mixed
        /// case like "iPhone"), then "Word" for an all-capitals word.
        func readings(_ token: String) -> [Reading] {
            let word = token.count > 1 ? token.replacingOccurrences(of: "’", with: "'") : token
            let lower = word.lowercased()
            let letters = word.filter(\.isLetter)
            let allUpper = !letters.isEmpty && letters.allSatisfy(\.isUppercase)
            let capitalized = word.first?.isUppercase == true && word.dropFirst() == word.dropFirst().lowercased()
            let mixed = !allUpper && !capitalized && word != lower
            var out = lookup(word)
            if word != lower && !mixed { out += lookup(lower) }
            if out.isEmpty && allUpper { out += lookup(lower.prefix(1).uppercased() + lower.dropFirst()) }
            return out.isEmpty ? [Reading()] : out
        }

        func tag(_ tokens: inout [Token]) {
            for i in tokens.indices where !tokens[i].isSentenceStart { tokens[i].readings = readings(tokens[i].text) }
        }
    }

    /// LanguageTool's rule-based disambiguator: each rule narrows, replaces or
    /// adds readings of the tokens it matches, in file order.
    final class Disambiguator: @unchecked Sendable {
        struct Wd { let token: String?; let lemma: String?; let pos: String? }
        enum Action: Int { case replace, remove, add, filter, filterAll }

        struct DRule {
            let id: String
            let pattern: Pattern
            let antipatterns: [Pattern]
            let action: Action
            let pos: String?
            let posTest: PosTest?          // `pos` as a full-match regex
            let wds: [Wd]
            let filterTests: [PosTest?]    // filterall: each element's tag as a regex
            let examples: [(text: String, marker: NSRange, input: String, output: String)]
        }

        private(set) var rules: [DRule] = []
        /// Tags the rules can set.
        var tagSet: Set<String> { Set(rules.flatMap { r in r.wds.compactMap(\.pos) + (r.action == .replace ? [r.pos].compactMap { $0 } : []) }) }
        private(set) var skipped: [String: Int] = [:]
        private var byWord: [String: [Int]] = [:]
        private var unindexed: [Int] = []

        init(file: URL) throws {
            try autoreleasepool {
                let doc = try XMLDocument(contentsOf: file, options: [])
                guard let root = doc.rootElement() else { return }
                // File order: LanguageTool applies the rules one after another.
                for case let el as XMLElement in root.children ?? [] {
                    if el.name == "rule" { add(el, id: el.attr("id") ?? "", group: []) }
                    if el.name == "rulegroup" {
                        let anti = el.elements(forName: "antipattern")
                        for (n, r) in el.elements(forName: "rule").enumerated() { add(r, id: "\(el.attr("id") ?? "")[\(n + 1)]", group: anti) }
                    }
                }
            }
            buildIndex()
        }

        /// Rules already loaded (from compiled rule data).
        init(rules: [DRule], skipped: [String: Int]) {
            self.rules = rules
            self.skipped = skipped
            buildIndex()
        }

        private func buildIndex() {
            for (i, r) in rules.enumerated() {
                if let words = r.pattern.elements.lazy.compactMap({ LanguageToolRules.requiredWords($0, lemmas: false) }).first {
                    for w in words { byWord[w, default: []].append(i) }
                } else {
                    unindexed.append(i)
                }
            }
        }

        private func add(_ el: XMLElement, id: String, group: [XMLElement]) {
            do {
                if el.attr("default") == "off" { throw Unsupported(reason: "off by default") }
                if !el.elements(forName: "filter").isEmpty { throw Unsupported(reason: "Java filter") }
                guard let p = el.elements(forName: "pattern").first, let d = el.elements(forName: "disambig").first else { throw Unsupported(reason: "other") }
                if !d.elements(forName: "match").isEmpty { throw Unsupported(reason: "match in action") }
                let action: Action
                switch d.attr("action") ?? "replace" {
                case "replace": action = .replace
                case "remove": action = .remove
                case "add": action = .add
                case "filter": action = .filter
                case "filterall": action = .filterAll
                case let other: throw Unsupported(reason: "action \(other)")
                }
                let pattern = try Rule.pattern(p, caseSensitive: p.attr("case_sensitive") == "yes")
                let anti = try (group + el.elements(forName: "antipattern")).map { try Rule.pattern($0, caseSensitive: $0.attr("case_sensitive") == "yes") }
                let wds = d.elements(forName: "wd").map { w in
                    Wd(token: (w.stringValue ?? "").isEmpty ? nil : w.stringValue, lemma: w.attr("lemma"), pos: w.attr("pos"))
                }
                let pos = d.attr("postag")
                let examples = el.elements(forName: "example").compactMap { e -> (String, NSRange, String, String)? in
                    guard e.attr("type") == "ambiguous", let i = e.attr("inputform"), let o = e.attr("outputform") else { return nil }
                    var text = "", marker = NSRange(location: NSNotFound, length: 0)
                    for node in e.children ?? [] {
                        let v = node.stringValue ?? ""
                        if (node as? XMLElement)?.name == "marker" { marker = NSRange(location: (text as NSString).length, length: (v as NSString).length) }
                        text += v
                    }
                    return (text, marker, i, o)
                }
                rules.append(DRule(id: id, pattern: pattern, antipatterns: anti, action: action, pos: pos,
                                   posTest: pos.map { PosTest.make($0, regexp: true) }, wds: wds,
                                   filterTests: pattern.elements.map { $0.test.pos.map { PosTest.make($0.pattern, regexp: true) } },
                                   examples: examples))
            } catch let e as Unsupported {
                skipped[e.reason, default: 0] += 1
            } catch {
                skipped["other", default: 0] += 1
            }
        }

        func apply(_ tokens: inout [Token], only ids: Set<String>? = nil) {
            var candidates = Set(unindexed)
            for t in tokens.dropFirst() { candidates.formUnion(byWord[t.lower] ?? []) }
            for index in candidates.sorted() {
                let rule = rules[index]
                if let ids, !ids.contains(rule.id) { continue }
                apply(rule, &tokens)
            }
        }

        func apply(_ rule: DRule, _ tokens: inout [Token]) {
            let snapshot = tokens
            var immune: Set<Int>?
            var start = 0
            while start < snapshot.count {
                guard let spans = rule.pattern.match(snapshot, at: start) else { start += 1; continue }
                let all = spans.flatMap { Array($0) }
                if immune == nil {
                    var set = Set<Int>()
                    for anti in rule.antipatterns { for s in snapshot.indices { anti.match(snapshot, at: s).map { for r in $0 { set.formUnion(r) } } } }
                    immune = set
                }
                if !all.contains(where: immune!.contains) { act(rule, spans, &tokens) }
                start = max((all.max() ?? start) + 1, start + 1)
            }
        }

        private func act(_ rule: DRule, _ spans: [Range<Int>], _ tokens: inout [Token]) {
            let hasMarker = rule.pattern.elements.contains(where: \.inMarker)
            let markedPairs = zip(rule.pattern.elements.indices, spans).filter { !hasMarker || rule.pattern.elements[$0.0].inMarker }
            let marked = markedPairs.flatMap { Array($0.1) }.filter { !tokens[$0].isSentenceStart }
            guard let first = marked.first else { return }
            func lemma(_ wd: Wd, _ t: Token) -> String { wd.lemma ?? wd.token ?? t.text }
            switch rule.action {
            case .replace:
                if !rule.wds.isEmpty {
                    guard rule.wds.count == marked.count else { return }
                    for (wd, i) in zip(rule.wds, marked) { tokens[i].readings = [Reading(lemma: lemma(wd, tokens[i]), tag: wd.pos)] }
                } else if let pos = rule.pos {
                    let t = tokens[first]
                    let l = t.readings.last(where: { $0.tag == pos && $0.lemma != nil })?.lemma ?? t.readings.first?.lemma
                    tokens[first].readings = [Reading(lemma: l, tag: pos)]
                }
            case .filter:
                guard let test = rule.posTest else { return }
                let keep = tokens[first].readings.filter { $0.tag != nil && test.matches($0.tag) }
                if !keep.isEmpty { tokens[first].readings = keep }
            case .filterAll:
                for (e, span) in markedPairs {
                    guard let test = rule.filterTests[e] else { continue }
                    for i in span where !tokens[i].isSentenceStart {
                        let keep = tokens[i].readings.filter { test.matches($0.tag) && $0.tag != nil }
                        if !keep.isEmpty { tokens[i].readings = keep }
                    }
                }
            case .remove:
                if !rule.wds.isEmpty {
                    guard rule.wds.count == marked.count else { return }
                    for (wd, i) in zip(rule.wds, marked) {
                        let text = tokens[i].text
                        tokens[i].readings.removeAll { r in
                            (wd.pos == nil || r.tag == wd.pos) && (wd.lemma == nil || r.lemma == wd.lemma) && (wd.token == nil || text == wd.token)
                        }
                        if tokens[i].readings.isEmpty { tokens[i].readings = [Reading()] }
                    }
                } else if let test = rule.posTest {
                    tokens[first].readings.removeAll { $0.tag != nil && test.matches($0.tag) }
                    if tokens[first].readings.isEmpty { tokens[first].readings = [Reading()] }
                }
            case .add:
                guard rule.wds.count == marked.count else { return }
                for (wd, i) in zip(rule.wds, marked) {
                    let r = Reading(lemma: lemma(wd, tokens[i]), tag: wd.pos)
                    if tokens[i].readings == [Reading()] { tokens[i].readings = [r] } else { tokens[i].readings.append(r) }
                }
            }
        }
    }
}

private extension XMLElement {
    func attr(_ name: String) -> String? { attribute(forName: name)?.stringValue }
}
