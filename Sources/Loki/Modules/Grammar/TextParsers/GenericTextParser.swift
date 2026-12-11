import Foundation

/// A parser returns offsets in the original editor text. The caller verifies
/// those offsets against the focused selection immediately before replacement.
struct GenericTextParser: WritingTextParser {
    func extract(_ text: String, from copy: WritingSelectionCopy?) -> ExtractedWritingContent {
        // Slack in a browser lands here. A draft with pills or styling only Slack's
        // parser can rebuild; plain text pasted over it would flatten them.
        if let native = copy?.chromium, let draft = SlackRichDraft(data: native, original: text),
           draft.containsFormatting || draft.hasLiteralLayout { return .unsupported }
        guard ProofreadingFormat.isPlainWritingText(text) else { return .unsupported }
        return .prose(NSRange(text.startIndex..., in: text))
    }

    private static let markdownStructure = try! NSRegularExpression(pattern: [
        #"[·•…–—]+|(?<!\S)(?:-{1,}|/+)(?!\S)|"(?:\\.|[^"\r\n])*"|“[^”\r\n]*”|«[^»\r\n]*»"#,
        #"(?m)^[ \t]{0,3}\[[^\]\r\n]+\]:[^\r\n]*|\]\[[^\]\r\n]*\]"#,
        #"(?m)^(?: {4}|\t)(?!(?:[ \t]*[-*+]|\s*\d+[.)])\s)[^\r\n]+"#,
        #"(?m)^ {0,3}(?:[-*_][ \t]*){3,}(?=\R|\z)|^ {0,3}={2,}[ \t]*(?=\R|\z)"#,
        #"(?m)^[ \t]*(?:>[ \t]*)+|!\[|(?<=\s)[-/]+(?=\s)"#,
        #"(?s)(?<!\x60)(\x60+)(?!\x60).+?(?<!\x60)\1(?!\x60)"#,
        #"(?s)<!--.*?(?:-->|\z)"#
    ].map { "(?:\($0))" }.joined(separator: "|"))

    static func proseRanges(in text: String, protecting additional: [NSRegularExpression] = []) -> [NSRange] {
        guard !ProofreadingFormat.isVerbatimDocument(text) else { return [] }
        let source = text as NSString
        let full = NSRange(location: 0, length: source.length)
        let marks = ([ProofreadingFormat.structure, markdownStructure] + additional).flatMap { $0.matches(in: text, range: full).map(\.range) }
            .sorted { $0.location < $1.location }
        var cursor = 0
        var prose: [NSRange] = []
        for mark in marks + [NSRange(location: source.length, length: 0)] {
            if mark.location > cursor {
                prose.append(NSRange(location: cursor, length: mark.location - cursor))
            }
            cursor = max(cursor, NSMaxRange(mark))
        }
        return prose
    }
}
