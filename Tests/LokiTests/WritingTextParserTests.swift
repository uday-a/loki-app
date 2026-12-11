import Foundation
import Testing
@testable import Loki

@MainActor
struct WritingTextParserTests {
    @Test func correctingAMisspelledQualifierKeepsItsRestriction() {
        let original = "Send only the curent copy of the review notes."
        for tone in TonePreset.allCases {
            #expect(SuggestionsViewModel.preservesWritingDetails(original: original, output: "Send only the current copy of the review notes.", tone: tone))
            #expect(!SuggestionsViewModel.preservesWritingDetails(original: original, output: "Send only the previous copy of the review notes.", tone: tone))
        }
        #expect(!WritingMeaning.preservesExplicitFacts("Send the curent copy.", in: "Send the copy."))
        #expect(!WritingMeaning.preservesExplicitFacts("Check the currant inventory.", in: "Check the current inventory."))
    }

    @Test func correctingAMisspelledDeadlineKeepsTheOrderOfEvents() {
        #expect(WritingMeaning.preservesExplicitFacts("befor merging", in: "before merging"))
        #expect(!WritingMeaning.preservesExplicitFacts("befor merging", in: "after merging"))
        #expect(!WritingMeaning.preservesExplicitFacts("befor merging", in: "when merging"))
    }

    @Test func proofreadingARecommendationCannotClaimTheWorkIsComplete() {
        #expect(!WritingMeaning.preservesExplicitFacts("we shoud keep the report", in: "We have kept the report."))
        #expect(WritingMeaning.preservesExplicitFacts("we shoud keep the report", in: "We should keep the report."))
    }
    @Test func theBundleSelectsTheParserEvenWhenTheTextLooksLikeAnotherApp() {
        #expect(WritingEditor(bundleIdentifier: "com.tinyspeck.slackmacgap") == .slack)
        #expect(WritingEditor(bundleIdentifier: "com.microsoft.teams") == .teams)
        #expect(WritingEditor(bundleIdentifier: "com.microsoft.teams2") == .teams)
        for id in [nil, "org.example.slack", "com.microsoft.teams2.other"] as [String?] {
            #expect(WritingEditor(bundleIdentifier: id) == .generic)
        }
        let input = "chek the draft"
        guard case .prose(let range) = WritingEditor.generic.parser.extract(input, from: nil) else {
            Issue.record("The generic parser should support an ordinary editor without a clipboard probe")
            return
        }
        #expect(range == NSRange(input.startIndex..., in: input))
    }

    @Test func teamsSelectsOnlyTheEditableWordsAroundMentionsAndAQuotedReply() {
        let text = "Jordan Avery Previous reply chek this update"
        let html = #"<div><at id="0">Jordan</at> <at id="1">Avery</at> <blockquote>Previous reply</blockquote> chek this update</div>"#
        let copy = WritingSelectionCopy(text: text, html: html, rtf: nil, chromium: nil)
        guard case .prose(let range) = WritingEditor.teams.parser.extract(text, from: copy) else {
            Issue.record("The Teams reply body should stay editable beside real mention and quote elements")
            return
        }
        #expect((text as NSString).substring(with: range) == "chek this update")
        let opaque = WritingSelectionCopy(text: "Jordan", html: #"<at id="1">Jordan</at>"#, rtf: nil, chromium: nil)
        guard case .unsupported = WritingEditor.teams.parser.extract("Jordan", from: opaque) else {
            Issue.record("A mention label must never become an editable range")
            return
        }
    }

    @Test func foreignClipboardFormatsCannotAuthorizeAnEdit() {
        let text = "@Jordan chek this"
        let native = SlackRichDraft.encode(#"{"ops":[{"insert":{"user":"U1"}},{"insert":" chek this"}]}"#)
        let copied = WritingSelectionCopy(text: text, html: nil, rtf: nil, chromium: native)
        guard case .structured = WritingEditor.slack.parser.extract(text, from: copied),
              case .unsupported = WritingEditor.teams.parser.extract(text, from: copied),
              case .unsupported = WritingEditor.generic.parser.extract(text, from: copied) else {
            Issue.record("Only Slack can interpret its native representation")
            return
        }
        // Slack in a browser uses the generic parser: a plain draft stays editable.
        let plain = WritingSelectionCopy(text: "chek this", html: nil, rtf: nil,
                                         chromium: SlackRichDraft.encode(#"{"ops":[{"insert":"chek this"}]}"#))
        guard case .prose = WritingEditor.generic.parser.extract("chek this", from: plain) else {
            Issue.record("A Slack draft without pills or styling should stay editable in a browser")
            return
        }
    }
}

/// ISSUE-019: an edit Loki refuses must say so in every editor. In ordinary
/// editors it used to close the card with nothing changed and nothing shown.
struct RefusedEditNoticeTests {
    @Test func everyEditorSaysWhenAnEditWasNotMade() {
        #expect(WritingEditor(bundleIdentifier: "com.apple.TextEdit").refusedEditNotice == "Edit not applied · the text changed or is formatted")
        #expect(WritingEditor(bundleIdentifier: "com.tinyspeck.slackmacgap").refusedEditNotice.contains("Slack"))
        #expect(WritingEditor(bundleIdentifier: nil).refusedEditNotice.isEmpty == false)
    }
}
