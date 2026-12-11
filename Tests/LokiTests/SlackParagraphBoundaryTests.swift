import Foundation
import Testing
@testable import Loki

@MainActor
struct SlackParagraphBoundaryTests {
    // Quill can include the terminal paragraph marker outside the selected text.
    // A blank line the user actually selected is independent of that marker.
    @Test(arguments: [0, 1, 2, 4], [false, true])
    func correctingProseKeepsSelectedBlankLinesAndBothMentions(blankLines: Int, hasTerminalMarker: Bool) async throws {
        let ending = String(repeating: "\n", count: blankLines)
        let text = "@Alex @Blair chek this" + ending
        var ops: [[String: Any]] = [
            ["insert": ["user": "U1"]], ["insert": " "], ["insert": ["user": "U2"]],
            ["insert": " chek this", "attributes": ["underline": true]]
        ]
        for _ in 0..<blankLines { ops.append(["insert": "\n"]) }
        if hasTerminalMarker { ops.append(["insert": "\n", "attributes": ["blockquote": true]]) }
        let data = try JSONSerialization.data(withJSONObject: ["ops": ops])
        let draft = try #require(SlackRichDraft(data: SlackRichDraft.encode(String(decoding: data, as: UTF8.self)), original: text))
        let rewritten = try await draft.rewriting { prose in
            #expect(prose == "chek this")
            return "check this"
        } verify: { _ in }
        #expect(rewritten == "@Alex @Blair check this" + ending)
        let result = try #require(draft.payload(for: rewritten).flatMap(SlackRichDraft.deltaJSON))
        let actual = try #require(JSONSerialization.jsonObject(with: result) as? NSDictionary)
        ops[3]["insert"] = " check this"
        #expect(actual.isEqual(to: ["ops": ops]))
    }

    @Test(arguments: ["chek this\n\n\n", "chek this\nother text", "other text\n"])
    func anExtraParagraphOrDifferentTextCannotBeStrippedAsATerminalMarker(copied: String) throws {
        let data = try JSONSerialization.data(withJSONObject: ["ops": [["insert": copied]]])
        #expect(SlackRichDraft(data: SlackRichDraft.encode(String(decoding: data, as: UTF8.self)), original: "chek this\n") == nil)
    }
}
