import AppKit
import Foundation

/// Slack's native clipboard representation. Keep embeds and block attributes
/// intact and change only string inserts whose position in the editor is known.
@MainActor
final class SlackRichDraft: WritingDraft {
    static let pasteboardType = NSPasteboard.PasteboardType("org.chromium.web-custom-data")
    let original: String
    let delta: NSDictionary
    private let ops: [[String: Any]]
    private struct Passage {
        let op: Int
        let local: NSRange
        let visible: NSRange
        let text: String
    }
    private let passages: [Passage]
    let hasLiteralLayout: Bool
    private(set) var plainClipboard = false
    private var replacements: [String: Data] = [:]

    /// Literal Markdown in a selection independently verified as plain text.
    convenience init?(plainMarkup text: String) {
        guard let data = try? JSONSerialization.data(withJSONObject: ["ops": [["insert": text]]]) else { return nil }
        self.init(data: Self.encode(String(decoding: data, as: UTF8.self)), original: text)
        guard hasLiteralLayout else { return nil }
        plainClipboard = true
    }

    init?(data: Data, original: String) {
        guard let json = Self.deltaJSON(in: data),
              let document = try? JSONSerialization.jsonObject(with: json) as? NSDictionary,
              let ops = document["ops"] as? [[String: Any]], !ops.isEmpty,
              ops.allSatisfy({ $0["insert"] is String || $0["insert"] is [String: Any] }) else { return nil }
        let visible = original as NSString
        var source = ""
        var starts: [Int] = []
        var offset = 0
        for op in ops {
            starts.append(offset)
            let fragment = op["insert"] as? String ?? "\u{fffc}"
            source += fragment
            offset += fragment.utf16.count
        }
        let writable = SlackTextParser.proseRanges(in: source)
        hasLiteralLayout = writable != [NSRange(location: 0, length: offset)]
        var codeLines = Set<Int>()
        var lineNumber = 0
        for op in ops {
            guard let string = op["insert"] as? String else { continue }
            let breaks = string.filter { $0 == "\n" }.count
            if (op["attributes"] as? [String: Any])?["code-block"] != nil {
                codeLines.formUnion(lineNumber..<(lineNumber + breaks))
            }
            lineNumber += breaks
        }
        lineNumber = 0
        var cursor = 0
        var index = 0
        var runs: [Passage] = []
        while index < ops.count {
            guard ops[index]["insert"] is String else { index += 1; continue }
            let start = index
            var group = ""
            while index < ops.count, let value = ops[index]["insert"] as? String {
                group += value
                index += 1
            }
            var opLine = lineNumber
            lineNumber += group.filter { $0 == "\n" }.count
            if group.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            let remaining = NSRange(location: cursor, length: visible.length - cursor)
            // A copied selection may include Quill's terminal paragraph newline.
            if index == ops.count, group.hasSuffix("\n"),
               visible.range(of: group, options: [.literal, .backwards, .anchored], range: remaining).location == NSNotFound {
                group.removeLast()
            }
            let found = visible.range(of: group, options: index == ops.count ? [.literal, .backwards] : .literal, range: remaining)
            guard found.location != NSNotFound else { return nil }
            if start == 0 && found.location != 0 { return nil }
            if index == ops.count && NSMaxRange(found) != visible.length { return nil }
            if start > 0 && index < ops.count,
               visible.range(of: group, options: [.literal, .backwards], range: remaining) != found { return nil }
            cursor = NSMaxRange(found)
            var position = found.location
            for i in start..<index {
                let string = ops[i]["insert"] as! String
                let attributes = ops[i]["attributes"] as? [String: Any] ?? [:]
                let supported = Set(["bold", "italic", "underline", "strike", "background", "color"])
                var currentLine = opLine
                opLine += string.filter { $0 == "\n" }.count
                if supported.isSuperset(of: attributes.keys) {
                    let ns = string as NSString
                    var at = 0
                    for line in string.components(separatedBy: "\n") {
                        let lineLength = line.utf16.count
                        let lineRange = NSRange(location: starts[i] + at, length: lineLength)
                        if !codeLines.contains(currentLine) {
                            for segment in writable {
                                let part = NSIntersectionRange(lineRange, segment)
                                guard part.length > 0 else { continue }
                                let slice = NSRange(location: part.location - starts[i], length: part.length)
                                let prose = ns.substring(with: slice).trimmingCharacters(in: .whitespacesAndNewlines)
                                guard prose.contains(where: \.isLetter) else { continue }
                                let local = ns.range(of: prose, options: .literal, range: slice)
                                let range = NSRange(location: position + local.location, length: local.length)
                                guard NSMaxRange(range) <= visible.length, visible.substring(with: range) == prose else { return nil }
                                runs.append(Passage(op: i, local: local, visible: range, text: prose))
                            }
                        }
                        at += lineLength + 1
                        currentLine += 1
                    }
                }
                position += string.utf16.count
            }
        }
        self.original = original
        self.delta = document
        self.ops = ops
        self.passages = runs
    }

    var containsFormatting: Bool {
        ops.contains { op in
            !(op["insert"] is String) || op.keys.contains { $0 != "insert" }
        }
    }
    func payload(for suggestion: String) -> Data? { replacements[suggestion] }

    var spellingRanges: [NSRange] { passages.map(\.visible) }

    func replacingSpelling(in range: NSRange, with word: String) -> String? {
        guard range.length > 0, let passage = passages.first(where: { NSIntersectionRange($0.visible, range) == range }),
              let text = ops[passage.op]["insert"] as? NSString else { return nil }
        let local = NSRange(location: passage.local.location + range.location - passage.visible.location, length: range.length)
        var edited = ops
        edited[passage.op]["insert"] = text.replacingCharacters(in: local, with: word)
        let result = (original as NSString).replacingCharacters(in: range, with: word)
        return try? register(result, operations: edited)
    }

    func paste(for suggestion: String) -> WritingPaste? {
        guard let payload = payload(for: suggestion) else { return nil }
        return plainClipboard ? .plain : .slack(original: delta, replacement: payload)
    }

    /// A word selection cannot contain an embed. Slack may append a block
    /// newline to the copied delta; that boundary is outside the selected word.
    static func wordFragment(_ data: Data, matching word: String) -> SlackRichDraft? {
        guard let json = deltaJSON(in: data),
              var document = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              var ops = document["ops"] as? [[String: Any]], !ops.isEmpty,
              ops.allSatisfy({ $0["insert"] is String }) else { return nil }
        let strings = ops.compactMap { $0["insert"] as? String }
        let text = strings.joined()
        if text == word { return SlackRichDraft(data: data, original: word) }
        guard text == word + "\n", let last = strings.last, last.hasSuffix("\n"),
              (ops[ops.count - 1]["attributes"] as? [String: Any])?["code-block"] == nil else { return nil }
        if last == "\n" { ops.removeLast() }
        else { ops[ops.count - 1]["insert"] = String(last.dropLast()) }
        document["ops"] = ops
        guard let normalized = try? JSONSerialization.data(withJSONObject: document) else { return nil }
        return SlackRichDraft(data: encode(String(decoding: normalized, as: UTF8.self)), original: word)
    }

    static func pasteboardItem(for text: String, native: Data) -> NSPasteboardItem? {
        let item = NSPasteboardItem()
        guard item.setString(text, forType: .string), item.setData(native, forType: pasteboardType) else { return nil }
        return item
    }

    static func sameOperations(_ first: Data, _ second: Data, word: String? = nil) -> Bool {
        func operations(_ data: Data) -> NSArray? {
            if let word { return wordFragment(data, matching: word)?.delta["ops"] as? NSArray }
            guard let json = deltaJSON(in: data),
                  let document = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { return nil }
            return document["ops"] as? NSArray
        }
        guard let lhs = operations(first), let rhs = operations(second) else { return false }
        return lhs.isEqual(rhs)
    }

    func rewrite(tone: TonePreset, language: String?, context: String?, client: MLXClient = .shared) async throws -> String {
        do {
            do {
                return try await rewritePass(tone: tone, language: language, context: context, client: client)
            } catch WritingOutputRejected.meaning where tone != .fixAndPolish && passages.count > 1 {
                // A collection of valid edits may change what a restriction in
                // another line applies to. Try smaller edits and recheck the whole draft.
                try Task.checkCancellation()
                return try await rewritePass(tone: .fixAndPolish, language: language, context: nil, client: client)
            }
        } catch let error where error is WritingOutputRejected || error is ProtectedTextChanged {
            // Piece-by-piece editing failed: rewrite the whole text instead,
            // with every pill and styled run locked, and rebuild Slack's format around them.
            try Task.checkCancellation()
            guard let whole = try? await wholeRewrite(tone: tone, language: language, context: context, client: client) else { throw error }
            return whole
        }
    }

    /// The selection as text, in order: plain runs the model may rewrite and
    /// locked runs (pills, links, styled text) kept verbatim with their ops.
    private enum Segment { case plain(String), locked(display: String, ops: [[String: Any]]) }

    /// nil when the copy has block formatting (lists, quotes, code blocks) or
    /// its runs can't be lined up with the visible text.
    private func segments() -> [Segment]? {
        let inline: Set<String> = ["bold", "italic", "underline", "strike", "background", "color", "link", "code"]
        let visible = original as NSString
        var result: [Segment] = []
        var cursor = 0
        var index = 0
        while index < ops.count {
            if var string = ops[index]["insert"] as? String {
                let attributes = ops[index]["attributes"] as? [String: Any] ?? [:]
                guard inline.isSuperset(of: attributes.keys) else { return nil }
                // A copied selection may include Quill's terminal paragraph newline.
                if index == ops.count - 1, string.hasSuffix("\n"), cursor + string.utf16.count > visible.length { string.removeLast() }
                let length = string.utf16.count
                guard cursor + length <= visible.length,
                      visible.substring(with: NSRange(location: cursor, length: length)) == string else { return nil }
                if !string.isEmpty {
                    let styled = !attributes.isEmpty && string.contains { $0.isLetter || $0.isNumber }
                    result.append(styled ? .locked(display: string, ops: [ops[index]]) : .plain(string))
                }
                cursor += length
                index += 1
            } else {
                // Consecutive embeds show as one run up to the next text op.
                var run: [[String: Any]] = []
                while index < ops.count, !(ops[index]["insert"] is String) { run.append(ops[index]); index += 1 }
                var end = visible.length
                if index < ops.count, let next = ops[index]["insert"] as? String, !next.isEmpty {
                    let probe = index == ops.count - 1 && next.hasSuffix("\n") ? String(next.dropLast()) : next
                    if !probe.isEmpty {
                        let found = visible.range(of: probe, options: .literal, range: NSRange(location: cursor, length: visible.length - cursor))
                        guard found.location != NSNotFound else { return nil }
                        end = found.location
                    }
                }
                let display = visible.substring(with: NSRange(location: cursor, length: end - cursor))
                guard !display.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                result.append(.locked(display: display, ops: run))
                cursor = end
            }
        }
        return cursor == visible.length ? result : nil
    }

    func wholeRewrite(tone: TonePreset, language: String?, context: String?, client: MLXClient) async throws -> String? {
        guard !plainClipboard, let segments = segments() else { return nil }
        let locked = segments.compactMap { if case .locked(let display, let ops) = $0 { (display, ops) } else { nil } }
        let raw = try await client.rephrase(text: original, tone: tone, language: language, screenContext: context,
                                            personalization: .writing, lockedTerms: Array(Set(locked.map(\.0))))
        let result = try await SuggestionsViewModel.finishGeneratedOutput(raw, original: original, tone: tone,
                                                                         language: language, screenContext: context, client: client)
        guard result != original else { return nil }
        // Each locked run must come back exactly as often as it was there.
        let text = result as NSString
        var placed: [(range: NSRange, ops: [[String: Any]])] = []
        for display in Set(locked.map(\.0)) {
            let owners = locked.filter { $0.0 == display }
            var found: [NSRange] = []
            var from = 0
            while from < text.length {
                let r = text.range(of: display, options: .literal, range: NSRange(location: from, length: text.length - from))
                guard r.location != NSNotFound else { break }
                found.append(r)
                from = NSMaxRange(r)
            }
            guard found.count == owners.count else { return nil }
            placed += zip(found, owners).map { ($0, $1.1) }
        }
        placed.sort { $0.range.location < $1.range.location }
        var operations: [[String: Any]] = []
        var cursor = 0
        for item in placed {
            guard item.range.location >= cursor else { return nil }   // overlapping runs
            if item.range.location > cursor {
                operations.append(["insert": text.substring(with: NSRange(location: cursor, length: item.range.location - cursor))])
            }
            operations += item.ops
            cursor = NSMaxRange(item.range)
        }
        if cursor < text.length { operations.append(["insert": text.substring(from: cursor)]) }
        if (ops.last?["insert"] as? String)?.hasSuffix("\n") == true,
           (operations.last?["insert"] as? String)?.hasSuffix("\n") != true { operations.append(["insert": "\n"]) }
        return try register(result, operations: operations)
    }

    private func rewritePass(tone: TonePreset, language: String?, context: String?, client: MLXClient) async throws -> String {
        var rejection: Error?
        let result = try await rewriting { prose in
            do {
                // Isolated markup labels lack the sentence that gives them
                // meaning. Proofread those labels while rephrasing the prose.
                let fragmentTone: TonePreset = self.passages.count > 1 && prose.split(whereSeparator: \.isWhitespace).count <= 3 ? .fixAndPolish : tone
                let raw = try await client.rephrase(text: prose, tone: fragmentTone, language: language, screenContext: context, personalization: .writing)
                return try await SuggestionsViewModel.finishGeneratedOutput(raw, original: prose, tone: fragmentTone, language: language, screenContext: context, client: client)
            } catch let error where error is WritingOutputRejected || error is ProtectedTextChanged {
                rejection = error
                return prose
            }
        } verify: { result in
            // Each passage already passed the detail and meaning checks.
            // Slack owns mention boundaries: re-parsing the combined display
            // text can mistake the next capitalized word for part of a name.
            if self.passages.count > 1 {
                try await client.verifyMeaning(of: result, against: self.original, spellingHints: "")
            }
        }
        if result == original, let rejection { throw rejection }
        return result
    }

    func rewriting(_ correct: (String) async throws -> String, verify: (String) async throws -> Void) async throws -> String {
        var edited = ops
        let preview = NSMutableString(string: original)
        for passage in passages.reversed() {
            try Task.checkCancellation()
            var replacement = try await correct(passage.text)
            guard !replacement.isEmpty, !replacement.contains(where: \.isNewline) else { throw WritingOutputRejected.formatting }
            let source = original as NSString
            let lineStart = source.lineRange(for: passage.visible).location
            let prefix = source.substring(with: NSRange(location: lineStart, length: passage.visible.location - lineStart))
            if prefix.last?.isWhitespace == true, passage.text.first?.isLetter == true,
               replacement.first.map({ ",:;".contains($0) }) == true {
                replacement = String(replacement.drop(while: { ",:;".contains($0) || $0.isWhitespace }))
            }
            if prefix.contains(where: \.isLetter),
               let first = replacement.first, first.isUppercase, passage.text.first?.isLowercase == true,
               replacement.prefix(while: \.isLetter).lowercased() == WritingMeaning.correctedFactWord(passage.text.prefix(while: \.isLetter).lowercased()),
               replacement.prefix(while: \.isLetter).count > 1 {
                replacement = first.lowercased() + replacement.dropFirst()
            }
            // A fragment ending against a mention or Markdown delimiter is not
            // a standalone sentence. Keep its original punctuation boundary.
            if NSMaxRange(passage.visible) < (original as NSString).length,
               passage.text.last?.isLetter == true || passage.text.last?.isNumber == true {
                while replacement.last.map({ ".!?".contains($0) }) == true { replacement.removeLast() }
            }
            guard !replacement.isEmpty else { throw WritingOutputRejected.empty }
            if replacement != passage.text,
               SlackTextParser.proseRanges(in: replacement) != [NSRange(location: 0, length: replacement.utf16.count)] {
                throw WritingOutputRejected.formatting
            }
            let text = edited[passage.op]["insert"] as! NSString
            edited[passage.op]["insert"] = text.replacingCharacters(in: passage.local, with: replacement)
            preview.replaceCharacters(in: passage.visible, with: replacement)
        }
        let result = preview as String
        guard result != original else { return original }
        try await verify(result)
        try Task.checkCancellation()
        return try register(result, operations: edited)
    }

    private func register(_ result: String, operations: [[String: Any]]) throws -> String {
        let out = delta.mutableCopy() as! NSMutableDictionary
        out["ops"] = operations
        let data = try JSONSerialization.data(withJSONObject: out)
        guard let json = String(data: data, encoding: .utf8) else { throw WritingOutputRejected.formatting }
        if replacements.count >= 32 { replacements.removeAll() }
        replacements[result] = Self.encode(json)
        return result
    }

    // Chromium Pickle: payload length, entry count, then length-prefixed
    // UTF-16LE key/value strings padded to 4-byte boundaries.
    static func deltaJSON(in data: Data) -> Data? {
        guard data.count <= 2_000_000 else { return nil }
        var offset = 0
        func integer() -> Int? {
            guard offset + 4 <= data.count else { return nil }
            defer { offset += 4 }
            return Int(data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) })
        }
        func string() -> String? {
            guard let units = integer(), units <= (data.count - offset) / 2 else { return nil }
            let end = offset + units * 2
            let value = String(data: data.subdata(in: offset..<end), encoding: .utf16LittleEndian)
            offset = (end + 3) & ~3
            return value
        }
        guard integer() == data.count - 4, let entries = integer(), entries <= 128 else { return nil }
        var json: Data?
        for _ in 0..<entries {
            guard let name = string(), let value = string() else { return nil }
            if name == "slack/texty" {
                guard json == nil else { return nil }
                json = Data(value.utf8)
            }
        }
        return offset == data.count ? json : nil
    }

    static func encode(_ json: String) -> Data {
        func integer(_ n: Int) -> Data { withUnsafeBytes(of: UInt32(n).littleEndian) { Data($0) } }
        var payload = integer(1)
        for string in ["slack/texty", json] {
            payload += integer(string.utf16.count)
            payload += string.data(using: .utf16LittleEndian)!
            while payload.count % 4 != 0 { payload.append(0) }
        }
        return integer(payload.count) + payload
    }
}
