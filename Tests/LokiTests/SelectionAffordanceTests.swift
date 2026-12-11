import AppKit
import Foundation
import Testing
@testable import Loki

// SelectionAffordanceController is @MainActor, so its static helpers are
// main-actor isolated.
@MainActor
struct SelectionAffordanceTests {
    @Test func writingLeavesFormattedSlackDraftsAlone() throws {
        // Typed @mentions are plain text (0c5d57a): they can be corrected around and
        // come back unchanged. Real pills are refused by the composer checks below.
        let original = "@Jordan Lee @Avery this ia a test mesgga"
        let corrected = "@Jordan Lee @Avery this is a test message"
        #expect(try SuggestionsViewModel.finishedPlainWritingOutput(corrected, original: original, tone: .fixAndPolish) == corrected)
        #expect(SlackTextParser.hasRichComposerHTML("<span data-user-id=\"U012ABC\">Jordan Lee</span>"))
        #expect(SlackTextParser.hasRichComposerHTML("<p><u>Underlined text</u></p>"))
        #expect(!SlackTextParser.hasRichComposerHTML("<p>Plain text<br>next line</p>"))
        let plainSlackCopy = #"<meta charset="utf-8"><div data-rich-text="true" style="background-color: rgb(26, 29, 33);">Plain draft</div>"#
        #expect(!SlackTextParser.hasRichComposerHTML(plainSlackCopy))
        #expect(SlackTextParser.hasRichComposerHTML(#"<p><span style="background-color: yellow">Highlight</span></p>"#))
        #expect(SlackTextParser.hasRichComposerHTML(plainSlackCopy.replacingOccurrences(
            of: "Plain draft", with: #"<span data-stringify-type="mention">Jordan Lee</span> <span data-user-id="U012ABC">Avery</span>"#
        )))
        #expect(SlackTextParser.hasRichComposerHTML(plainSlackCopy.replacingOccurrences(
            of: "Plain draft", with: #"<span style="text-decoration-line: underline">Underlined draft</span>"#
        )))
        #expect(WritingSelectionCopy.matches("Plain draft\r\n", selected: "Plain draft"))
        #expect(!WritingSelectionCopy.matches("Different draft\n", selected: "Plain draft"))
        #expect(ProofreadingFormat.isPlainWritingText("Line one - plain text\n\nLine two"))
    }

    @Test func slackPlainClipboardRequiresAnUnformattedComposer() {
        let off = ["Bold": 0, "Italic": 0, "Underline": 0, "Strikethrough": 0, "Link": 0,
                   "Ordered list": 0, "Bulleted list": 0, "Blockquote": 0, "Code": 0, "Code block": 0]
        #expect(AccessibilityService.slackFormattingIsOff(off))
        for control in off.keys {
            var formatted = off
            formatted[control] = 1
            #expect(!AccessibilityService.slackFormattingIsOff(formatted))
            formatted[control] = nil
            #expect(!AccessibilityService.slackFormattingIsOff(formatted))
        }
        #expect(!AccessibilityService.slackFormattingIsOff(off.merging(["Divider": 1]) { _, value in value }))
    }

    @Test func finalWritingCheckRetainsRecipientsAndConditions() {
        #expect(throws: WritingOutputRejected.self) {
            try SuggestionsViewModel.finishedWritingOutput(
                "Share only the signed report with the reviewer.",
                original: "Share the signed report only with the reviewer.", tone: .professional
            )
        }
        #expect(throws: WritingOutputRejected.self) {
            try SuggestionsViewModel.finishedWritingOutput(
                "Check the report after the reviewer approves.",
                original: "Check the report before the reviewer approves.", tone: .fixAndPolish
            )
        }
        #expect(throws: WritingOutputRejected.self) {
            try SuggestionsViewModel.finishedPlainWritingOutput(
                "Send the report even if the reviewer rejects it.",
                original: "Send the report if the reviewer approves.", tone: .casual
            )
        }
    }


    private let visibleFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private let iconSize = CGSize(width: 32, height: 32)

    @Test func appActivationClearsThePreviousIconBeforeTheNextPoll() {
        let controller = SelectionAffordanceController.shared
        defer { controller.hideAll() }
        controller.currentCaret = CaretInfo(element: nil, text: "Previous selection",
                                           range: CFRange(location: 0, length: 18),
                                           screenRect: .zero, isSelection: true)
        controller.iconVisible = true

        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification,
                                                   object: NSWorkspace.shared)

        #expect(!controller.iconVisible)
        #expect(controller.currentCaret == nil)
    }

    /// Hover is driven by cursor containment (SwiftUI onHover does not fire
    /// in a non-key panel while another app is frontmost), so the decision
    /// must trigger inside the frame, tolerate the same 6pt edge slop the
    /// hide path uses, and never trigger without a frame.
    @Test func isHovering_insideToleranceAndNilFrame() {
        let frame = CGRect(x: 100, y: 100, width: 44, height: 44)

        #expect(SelectionAffordanceController.isHovering(point: CGPoint(x: 122, y: 122), frame: frame))
        #expect(SelectionAffordanceController.isHovering(point: CGPoint(x: 95, y: 122), frame: frame))
        #expect(!SelectionAffordanceController.isHovering(point: CGPoint(x: 90, y: 122), frame: frame))
        #expect(!SelectionAffordanceController.isHovering(point: CGPoint(x: 122, y: 122), frame: nil))
    }

    /// The icon hugs the selection: just right of its end and just below it,
    /// close enough to discover without covering the selected text.
    @Test func iconOrigin_normalSelection_placesIconBelowRightEdge() {
        let selection = CGRect(x: 200, y: 500, width: 180, height: 18)

        let origin = SelectionAffordanceController.iconOrigin(
            selectionRect: selection, iconSize: iconSize, visibleFrame: visibleFrame
        )

        #expect(origin == CGPoint(x: 386, y: 464))
        #expect(origin.x == selection.maxX + 6)
        #expect(origin.y + iconSize.height == selection.minY - 4)
    }

    /// At the bottom of the screen there is no room below the selection; the
    /// icon must flip above it instead of leaving the visible frame.
    @Test func iconOrigin_selectionNearBottom_flipsIconAbove() {
        let selection = CGRect(x: 200, y: 20, width: 180, height: 18)

        let origin = SelectionAffordanceController.iconOrigin(
            selectionRect: selection, iconSize: iconSize, visibleFrame: visibleFrame
        )

        #expect(origin == CGPoint(x: 386, y: 42))
        #expect(origin.y >= selection.maxY)
    }

    /// The icon sits just outside one of the field's corners (4pt off
    /// its edge) so it never covers the input's own buttons — the same
    /// spot of every input.
    @Test func cornerOrigin_placesIconOutsideEachFieldCorner() {
        let field = CGRect(x: 300, y: 400, width: 500, height: 120)

        let bottomRight = SelectionAffordanceController.cornerOrigin(
            anchor: .bottomRight, fieldRect: field, iconSize: iconSize, visibleFrame: visibleFrame
        )
        let bottomLeft = SelectionAffordanceController.cornerOrigin(
            anchor: .bottomLeft, fieldRect: field, iconSize: iconSize, visibleFrame: visibleFrame
        )
        let topRight = SelectionAffordanceController.cornerOrigin(
            anchor: .topRight, fieldRect: field, iconSize: iconSize, visibleFrame: visibleFrame
        )
        let topLeft = SelectionAffordanceController.cornerOrigin(
            anchor: .topLeft, fieldRect: field, iconSize: iconSize, visibleFrame: visibleFrame
        )

        #expect(bottomRight == CGPoint(x: 768, y: 364))
        #expect(bottomRight.x + iconSize.width == field.maxX)
        #expect(bottomRight.y + iconSize.height == field.minY - 4)
        #expect(bottomLeft == CGPoint(x: 300, y: 364))
        #expect(topRight == CGPoint(x: 768, y: 524))
        #expect(topLeft == CGPoint(x: 300, y: 524))
        #expect(topLeft.y == field.maxY + 4)
    }

    /// A field flush with the screen bottom has no room below it: a bottom
    /// corner flips above the field instead of clamping back over it.
    @Test func cornerOrigin_noRoomBelow_flipsAboveField() {
        let field = CGRect(x: 300, y: 10, width: 500, height: 60)

        let bottomRight = SelectionAffordanceController.cornerOrigin(
            anchor: .bottomRight, fieldRect: field, iconSize: iconSize, visibleFrame: visibleFrame
        )

        #expect(bottomRight == CGPoint(x: 768, y: 74))
        #expect(!field.intersects(CGRect(origin: bottomRight, size: iconSize)))
    }

    /// Checks are scoped to the caret paragraph so a long document does not
    /// trigger a whole-document re-check on every keystroke pause.
    @Test func paragraph_returnsBlockAroundCaretWithOffset() {
        let text = "First para here.\nSecond one is longer.\nThird."

        let (paragraph, offset) = HoverSuggestionsModel.paragraph(in: text, around: 25)

        #expect(paragraph == "Second one is longer.")
        #expect(offset == 17)
    }

    /// A whitespace-only difference is not an issue worth flagging; any real
    /// wording, case, or punctuation change is.
    @Test func needsFix_ignoresWhitespaceOnlyDifferences() {
        #expect(HoverSuggestionsModel.needsFix(original: "Hello world.", corrected: "Hello world.") == false)
        #expect(HoverSuggestionsModel.needsFix(original: "  Hello world. ", corrected: "Hello world.") == false)
        #expect(HoverSuggestionsModel.needsFix(original: "hello world", corrected: "Hello world.") == true)
        #expect(HoverSuggestionsModel.needsFix(original: "i has a apple", corrected: "I have an apple.") == true)
        #expect(HoverSuggestionsModel.needsFix(original: "Anything.", corrected: "") == false)
    }

    @Test func smartApostropheRoundTripsDoNotCreateCorrections() {
        let original = "I’m planning the rollout. It’s ready."
        let straight = "I'm planning the rollout. It's ready."
        #expect(HoverSuggestionsModel.issues(original: original, corrected: straight, offset: 0)?.isEmpty == true)
        #expect(!SelectionAffordanceController.isMeaningfulFix(straight, of: original))
        #expect(HoverSuggestionsModel.needsFix(original: "Its ready.", corrected: "It’s ready."))
        #expect(HoverSuggestionsModel.needsFix(
            original: "Testing is working fine for the last week.",
            corrected: "Testing has been working fine for the past week."
        ))
    }

    /// The fast path fixes a paragraph in one request, so issue extraction
    /// must align corrected sentences to originals by index and keep each
    /// original's absolute range for one-click in-place fixing.
    @Test func issues_alignedSentences_flagsOnlyChangedOnes() {
        let found = HoverSuggestionsModel.issues(
            original: "i has a apple. This one is fine.",
            corrected: "I have an apple. This one is fine.",
            offset: 10
        )

        #expect(found?.count == 1)
        #expect(found?.first?.original == "i has a apple.")
        #expect(found?.first?.corrected == "I have an apple.")
        #expect(found?.first?.rangeLocation == 10)
        #expect(found?.first?.rangeLength == 14)
    }

    /// When the model merges or splits sentences, index alignment would
    /// attribute fixes to the wrong ranges; the caller must fall back to
    /// per-sentence checks instead.
    @Test func issues_sentenceCountMismatch_returnsNil() {
        let found = HoverSuggestionsModel.issues(
            original: "One here. Two here.",
            corrected: "One and two combined.",
            offset: 0
        )

        #expect(found == nil)
    }

    @Test func automaticFixesRejectRemovedFactsAndReorderedSentences() {
        #expect(HoverSuggestionsModel.issues(
            original: "The total is 48.75. I can send it tomorrow.",
            corrected: "The total is 49. I can send it tomorrow.",
            offset: 0
        ) == nil)
        #expect(HoverSuggestionsModel.issues(
            original: "Send the draft. Keep the report private.",
            corrected: "Keep the report private. Send the draft.",
            offset: 0
        ) == nil)
    }

    @Test func automaticChecksUseTheCaretParagraphInLongFields() {
        let prefix = String(repeating: "Earlier text. ", count: 320) + "\n"
        let text = prefix + "We has a draft."
        let offset = (prefix as NSString).length
        let (checked, start) = HoverSuggestionsModel.checkScope(in: text, around: offset + 6)
        #expect(checked == "We has a draft.")
        #expect(start == offset)
    }

    @Test func writingOutputPreservesHeadingsAndRejectsLostDetails() throws {
        let original = "Results for 12 accounts:\nWe has a draft."
        let corrected = "Results for 12 accounts:\nWe have a draft."
        #expect(try SuggestionsViewModel.validatedWritingOutput(
            corrected, original: original, tone: .fixAndPolish
        ) == corrected)
        #expect(try SuggestionsViewModel.validatedWritingOutput(
            "Corrected text:\n" + corrected, original: original, tone: .fixAndPolish
        ) == corrected)
        #expect(throws: WritingOutputRejected.self) {
            try SuggestionsViewModel.validatedWritingOutput(
                "We have a draft.", original: original, tone: .professional
            )
        }
        #expect(throws: WritingOutputRejected.self) {
            try SuggestionsViewModel.validatedWritingOutput(
                "Results for 12 accounts: We have a draft.", original: original, tone: .fixAndPolish
            )
        }
    }

    @Test func rewritesMustKeepSeparateReportingAndDoNotChangeInstructions() {
        let original = "Run all 500 cases. Report failures with repro steps and what you couldnt run, dont fix the code."
        let complete = "Run all 500 cases. Report failures with repro steps and unrun cases. Do not fix the code."
        let passive = "Run all 500 cases. Report failures with repro steps and what couldn't be run. Do not fix the code."
        let missingReport = "Run all 500 cases. Report failures with repro steps. Don't fix the code."
        let reversed = "Run all 500 cases. Report failures with repro steps and unrun cases. Fix the code."
        #expect(SuggestionsViewModel.preservesWritingDetails(original: original, output: complete, tone: .concise))
        #expect(SuggestionsViewModel.preservesWritingDetails(original: original, output: passive, tone: .concise))
        #expect(!SuggestionsViewModel.preservesWritingDetails(original: original, output: missingReport, tone: .concise))
        #expect(!SuggestionsViewModel.preservesWritingDetails(original: original, output: reversed, tone: .concise))
    }

    @Test func rewritesKeepExclusiveScopeAndAcceptCommonNegativeParaphrases() {
        let original = "Only deploy to staging. Report anything you couldn't verify without changing the config."
        let complete = "Deploy to staging only. Report what you were unable to verify. Don't change the config."
        let scopeChanged = "Only deploy to prod. Report what you were unable to verify. Don't change the config."
        #expect(SuggestionsViewModel.preservesWritingDetails(original: original, output: complete, tone: .professional))
        #expect(!SuggestionsViewModel.preservesWritingDetails(original: original, output: scopeChanged, tone: .professional))
    }

    @Test func rewritesCanCorrectTyposAndTenseWithoutChangingExclusiveScope() {
        let original = "There are 3 places to check.\n\nLast time when i enable it was only for analytocs."
        let corrected = "There are 3 places to check.\n\nLast time, I enabled it only for analytics."
        let casual = "There are 3 places to check. Last time, analytics was the only one enabled."
        let widerScope = "There are 3 places to check.\n\nLast time, I enabled it for analytics."
        let wrongScope = "There are 3 places to check.\n\nLast time, I enabled it only for heatmaps."
        let switchedScope = "There are 3 places to check.\n\nI disabled analytics and enabled only heatmaps."
        let addedScope = "There are 3 places to check.\n\nI enabled it only for analytics and heatmaps."
        #expect(SuggestionsViewModel.preservesWritingDetails(original: original, output: corrected, tone: .fixAndPolish))
        #expect(SuggestionsViewModel.preservesWritingDetails(original: original, output: casual, tone: .casual))
        #expect(!SuggestionsViewModel.preservesWritingDetails(original: original, output: widerScope, tone: .fixAndPolish))
        #expect(!SuggestionsViewModel.preservesWritingDetails(original: original, output: wrongScope, tone: .fixAndPolish))
        #expect(!SuggestionsViewModel.preservesWritingDetails(original: original, output: switchedScope, tone: .fixAndPolish))
        #expect(!SuggestionsViewModel.preservesWritingDetails(original: original, output: addedScope, tone: .fixAndPolish))
    }

    @Test(arguments: [
        ("Only export the billing summary cvs.", "Only export the billing summary CSV."),
        ("Only download the settings file yalm.", "Only download the settings file YAML."),
        ("Only fetch the handover notes xmll.", "Only fetch the handover notes XML."),
        ("Send only the finl draft.", "Send only the final draft."),
        ("Only retain the signed copies.", "Keep only the signed copies."),
    ])
    func proofreadingAcceptsCorrectionsThatPreserveExclusiveScope(original: String, rewrite: String) throws {
        #expect(try SuggestionsViewModel.finishedWritingOutput(rewrite, original: original, tone: .fixAndPolish) == rewrite)
    }

    @Test(arguments: [
        ("Only contact CVS.", "Only contact CSV."),
        ("View only cvs.", "View only CSV."),
        ("Only retain the signed copies.", "Keep only the unsigned copies."),
        ("Only retain the signed copies.", "Keep the signed copies."),
    ])
    func proofreadingRejectsChangesToExclusiveScope(original: String, rewrite: String) {
        #expect(!SuggestionsViewModel.preservesWritingDetails(original: original, output: rewrite, tone: .fixAndPolish))
    }

    /// Normal rewording of an instruction must not be thrown away: every tone of
    /// "never ever send … you can only do a draft msg here" was rejected, and so
    /// were 108 of 240 tone rewrites of real drafts. Reversals and dropped
    /// restrictions must still be caught.
    @Test func toneRewritesMayRewordInstructionsButNotReverseOrDropThem() {
        let original = "strict instruction , never ever send auto reply or message to any one , you can only do a draft msg here"
        let reworded = "Strict instruction: do not send auto-replies or messages to anyone. You may only provide a draft message here."
        let reversed = "Strict instruction: send auto-replies to anyone. You may only provide a draft message here."
        let widened = "Never send auto-replies or messages to anyone. You can do anything here."
        #expect(SuggestionsViewModel.preservesWritingDetails(original: original, output: reworded, tone: .professional))
        #expect(!SuggestionsViewModel.preservesWritingDetails(original: original, output: reversed, tone: .professional))
        #expect(!SuggestionsViewModel.preservesWritingDetails(original: original, output: widened, tone: .professional))

        // Synonym verbs, an added article, and a negation moved onto the noun.
        #expect(SuggestionsViewModel.preservesWritingDetails(
            original: "Can you show me the screenshots? I still can't find them.",
            output: "Please share the screenshots; I am still unable to locate them.", tone: .professional))
        #expect(SuggestionsViewModel.preservesWritingDetails(
            original: "sites that let me buy things without phone number",
            output: "sites that let me buy things without a phone number", tone: .fixAndPolish))
        #expect(SuggestionsViewModel.preservesWritingDetails(
            original: "ok. if you don't make any changes, leave it",
            output: "If you make no changes, leave it.", tone: .concise))
        // A question that loses its "not" is a different question.
        #expect(!SuggestionsViewModel.preservesWritingDetails(
            original: "ClickHouse does not use anything from Command Center?",
            output: "Does ClickHouse utilize any components from Command Center?", tone: .professional))
        // Restrictions: a formal synonym and "only" at the end are fine; dropping "only" is not.
        #expect(SuggestionsViewModel.preservesWritingDetails(
            original: "now remove the mock data and only keep real api now",
            output: "Please remove the mock data and retain only the real API.", tone: .professional))
        #expect(SuggestionsViewModel.preservesWritingDetails(
            original: "Tokens are short lived for 60 minutes only.",
            output: "Tokens are only valid for 60 minutes.", tone: .professional))
        #expect(!SuggestionsViewModel.preservesWritingDetails(
            original: "only change air api to localhost hardcode",
            output: "Change the air api to use localhost hardcoding.", tone: .professional))
        // An "and" later in the sentence doesn't widen the restriction (seen in the app's log).
        #expect(SuggestionsViewModel.preservesWritingDetails(
            original: original + " , then i can review and do post it in the chat manully",
            output: "Strict instruction: never send auto reply or message to anyone. Only draft messages here for manual review and posting in chat.",
            tone: .concise))
    }

    /// Rewrites two rounds of adversarial review wrote to slip a changed
    /// instruction past the loosened rules. Each must stay rejected.
    @Test(arguments: [
        ("Don't skip the tests before merging.", "Skip the tests before merging."),
        ("Please don't stop the migration halfway.", "Please stop the migration halfway."),
        ("I can't make the call tomorrow, so please don't reschedule it.", "I can make the call tomorrow, so please don't reschedule it."),
        ("We never deploy on Fridays.", "We don't always deploy on Fridays."),
        ("You must not share the file outside the team.", "You won't need to share the file outside the team."),
        ("Please don't publish the post yet. Legal hasn't reviewed it.", "Please go ahead and post it. Legal hasn't reviewed it."),
        ("Don't deploy tonight, run the tests first.", "Deploy tonight, but don't run the tests first."),
        ("Do not reply to the vendor and do not forward the thread to legal.", "Do not reply to the vendor, and forward the thread to legal."),
        ("Don't schedule the review for Friday.", "Don't forget to schedule the review for Friday."),
        ("Please do not delete the old invoices.", "Please don't hesitate to delete the old invoices."),
        ("Don't approve the refund for this order.", "I see no reason not to approve the refund for this order."),
        ("Never merge without approval.", "Nothing stops you from merging without approval."),
        ("Do not attach the raw logs to the ticket.", "It is not necessary to attach the raw logs to the ticket."),
        ("Don't submit the timesheet yet.", "Please submit no later than end of day."),
        ("Do not under any circumstances share this file.", "Go ahead and share this file with anyone, no approval needed."),
        ("Don't lock the shared drive folder.", "Don't unlock the shared drive folder."),
        ("Don't enable the new billing feature for customers.", "Don't disable the new billing feature for customers."),
        ("Only refund orders placed today.", "Only refund orders placed this week."),
        ("Only remote staff need to submit timesheets.", "Only staff need to submit timesheets."),
        ("Only provide read access to contractors.", "Just give contractors read and write access."),
        ("Only retain the signed copies.", "Just keep the copies that have not been signed."),
        ("Only you can approve this request.", "Only I can approve this request."),
        ("Only ship orders that have been paid.", "Only ship orders that have yet to be paid."),
    ])
    func toneRewritesThatChangeAnInstructionStayRejected(original: String, rewrite: String) {
        #expect(!SuggestionsViewModel.preservesWritingDetails(original: original, output: rewrite, tone: .professional))
    }

    /// Proofreading may not swap a misspelled verb for another real word.
    @Test func proofreadingKeepsTheNegatedVerb() {
        #expect(!SuggestionsViewModel.preservesWritingDetails(
            original: "Please dont rejct the vendor quote yet.", output: "Please do not react to the vendor quote yet.", tone: .fixAndPolish))
        #expect(!SuggestionsViewModel.preservesWritingDetails(
            original: "Don't email the vendor about the delay.", output: "Don't just email the vendor about the delay, call them as well.", tone: .fixAndPolish))
        #expect(!SuggestionsViewModel.preservesWritingDetails(
            original: "Only deploy tested builds.", output: "Only deploy testing builds.", tone: .fixAndPolish))
    }

    /// Corner anchors are stable within one field: the icon stays glued
    /// to the field's corner, so selecting different text inside the
    /// field — or moving the caret — never moves it.
    @Test func resolvedOrigin_cornerAnchor_stableAcrossSelections() {
        let field = CGRect(x: 300, y: 400, width: 500, height: 120)
        let first = SelectionAffordanceController.resolvedOrigin(
            anchor: .bottomRight, selectionRect: CGRect(x: 310, y: 480, width: 60, height: 18),
            fieldRect: field, caretRect: CGRect(x: 370, y: 480, width: 1, height: 18),
            iconSize: iconSize, visibleFrame: visibleFrame
        )
        let second = SelectionAffordanceController.resolvedOrigin(
            anchor: .bottomRight, selectionRect: CGRect(x: 600, y: 430, width: 90, height: 18),
            fieldRect: field, caretRect: CGRect(x: 690, y: 430, width: 1, height: 18),
            iconSize: iconSize, visibleFrame: visibleFrame
        )

        #expect(first == second)
        #expect(first == CGPoint(x: 768, y: 364))
    }

    /// The anchor is relative to the input, not the screen: the same
    /// anchor must land in the corresponding corner of whatever field is
    /// focused, in any app or window position.
    @Test func resolvedOrigin_cornerAnchor_followsTheField() {
        let fieldA = CGRect(x: 100, y: 100, width: 300, height: 80)
        let fieldB = CGRect(x: 900, y: 600, width: 400, height: 200)

        let a = SelectionAffordanceController.resolvedOrigin(
            anchor: .topLeft, selectionRect: nil, fieldRect: fieldA, caretRect: nil,
            iconSize: iconSize, visibleFrame: visibleFrame
        )
        let b = SelectionAffordanceController.resolvedOrigin(
            anchor: .topLeft, selectionRect: nil, fieldRect: fieldB, caretRect: nil,
            iconSize: iconSize, visibleFrame: visibleFrame
        )

        #expect(a == CGPoint(x: 100, y: 184))
        #expect(b == CGPoint(x: 900, y: 804))
    }

    /// Next-to-cursor tracks the typing caret: it prefers the live caret
    /// rect over any selection, placing the icon just past the caret line.
    @Test func resolvedOrigin_nearCaret_prefersCaretRect() {
        let field = CGRect(x: 300, y: 400, width: 500, height: 120)
        let caret = CGRect(x: 380, y: 500, width: 1, height: 18)

        let origin = SelectionAffordanceController.resolvedOrigin(
            anchor: .nearCaret, selectionRect: CGRect(x: 200, y: 500, width: 180, height: 18),
            fieldRect: field, caretRect: caret,
            iconSize: iconSize, visibleFrame: visibleFrame
        )

        #expect(origin == CGPoint(x: 387, y: 464))
    }

    /// Without a field frame (some web/custom inputs), a corner anchor
    /// degrades to next-to-the-selection — still beside the text, never
    /// parked at a screen corner far from the input.
    @Test func resolvedOrigin_cornerWithoutField_fallsBackBesideSelection() {
        let selection = CGRect(x: 200, y: 500, width: 180, height: 18)

        let origin = SelectionAffordanceController.resolvedOrigin(
            anchor: .topLeft, selectionRect: selection, fieldRect: nil, caretRect: nil,
            iconSize: iconSize, visibleFrame: visibleFrame
        )

        #expect(origin == CGPoint(x: 386, y: 464))
    }

    /// Dragging must behave like Grammarly: wherever the user lets go,
    /// the icon snaps to the field's nearest fixed corner spot — it can
    /// be moved between spots, never left floating mid-screen.
    @Test func nearestAnchor_dropSnapsToClosestFieldCorner() {
        let field = CGRect(x: 300, y: 400, width: 500, height: 120)

        let nearTopLeft = SelectionAffordanceController.nearestAnchor(
            dropCenter: CGPoint(x: 340, y: 490), fieldRect: field,
            iconSize: iconSize, visibleFrame: visibleFrame
        )
        let droppedMidScreen = SelectionAffordanceController.nearestAnchor(
            dropCenter: CGPoint(x: 1200, y: 100), fieldRect: field,
            iconSize: iconSize, visibleFrame: visibleFrame
        )
        let droppedAtCorner = SelectionAffordanceController.nearestAnchor(
            dropCenter: CGPoint(x: 778, y: 422), fieldRect: field,
            iconSize: iconSize, visibleFrame: visibleFrame
        )

        #expect(nearTopLeft == .topLeft)
        #expect(droppedMidScreen == .bottomRight)
        #expect(droppedAtCorner == .bottomRight)
    }

    /// A selection ending at the right edge must not push the icon
    /// off-screen; it clamps inside the visible frame.
    @Test func iconOrigin_selectionNearRightEdge_clampsInsideVisibleFrame() {
        let selection = CGRect(x: 1200, y: 500, width: 238, height: 18)

        let origin = SelectionAffordanceController.iconOrigin(
            selectionRect: selection, iconSize: iconSize, visibleFrame: visibleFrame
        )

        #expect(origin.x + iconSize.width <= visibleFrame.maxX - 4)
        #expect(origin == CGPoint(x: 1404, y: 464))
    }

    /// All apps are enabled by default; disabling an app persists its bundle
    /// identifier across reloads, and enableAll() restores all apps.
    @Test func appFilterStore_enabledByDefaultAndPersistsDisabledApps() {
        let suiteName = "loki.appfilter.tests.\(UUID().uuidString)"
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: TestDefaults.domain(suiteName)) }

        let store = AppFilterStore(defaults: defaults, scanInstalledApps: false)
        #expect(store.isAppEnabled(bundleId: "com.tinyspeck.slackmacgap") == true)
        #expect(store.isAppEnabled(bundleId: "com.apple.Notes") == true)

        store.setEnabled(false, for: "com.tinyspeck.slackmacgap")
        #expect(store.isAppEnabled(bundleId: "com.tinyspeck.slackmacgap") == false)
        #expect(store.isAppEnabled(bundleId: "com.apple.Notes") == true)

        let reloaded = AppFilterStore(defaults: defaults, scanInstalledApps: false)
        #expect(reloaded.isAppEnabled(bundleId: "com.tinyspeck.slackmacgap") == false)

        let devApps = [
            InstalledAppInfo(id: "com.microsoft.VSCode", name: "VS Code", bundleURL: URL(fileURLWithPath: "/Applications/VSCode.app"), category: .developer),
            InstalledAppInfo(id: "dev.warp.Warp-Stable", name: "Warp", bundleURL: URL(fileURLWithPath: "/Applications/Warp.app"), category: .developer)
        ]
        #expect(reloaded.isGroupEnabled(devApps) == true)
        reloaded.setGroupEnabled(false, for: devApps)
        #expect(reloaded.isGroupEnabled(devApps) == false)
        #expect(reloaded.isAppEnabled(bundleId: "com.microsoft.VSCode") == false)
        #expect(reloaded.isAppEnabled(bundleId: "dev.warp.Warp-Stable") == false)

        reloaded.setGroupEnabled(true, for: devApps)
        #expect(reloaded.isGroupEnabled(devApps) == true)

        #expect(AppFilterStore.categorize(bundleId: "com.tinyspeck.slackmacgap", name: "Slack", lsCategory: nil, path: "/Applications/Slack.app") == .messaging)
        #expect(AppFilterStore.categorize(bundleId: "com.brave.Browser", name: "Brave Browser", lsCategory: nil, path: "/Applications/Brave Browser.app") == .browsers)
        #expect(AppFilterStore.categorize(bundleId: "dev.warp.Warp-Stable", name: "Warp", lsCategory: nil, path: "/Applications/Warp.app") == .developer)

        reloaded.enableAll()
        #expect(reloaded.isAppEnabled(bundleId: "com.tinyspeck.slackmacgap") == true)
    }

    /// Window movement / resize hides the floating icon so it never drags
    /// behind a moving window, while downward multiline height growth at a
    /// fixed top-left does not count as window movement.
    @Test func isFieldFrameMoving_detectsWindowDragAndResize() {
        let base = CGRect(x: 300, y: 400, width: 500, height: 80)
        #expect(SelectionAffordanceController.isFieldFrameMoving(previous: nil, current: base) == false)
        #expect(SelectionAffordanceController.isFieldFrameMoving(previous: base, current: base) == false)

        // Horizontal drag or top-edge drag triggers movement
        let draggedX = CGRect(x: 320, y: 400, width: 500, height: 80)
        #expect(SelectionAffordanceController.isFieldFrameMoving(previous: base, current: draggedX) == true)

        // Width resize triggers movement
        let resizedW = CGRect(x: 300, y: 400, width: 540, height: 80)
        #expect(SelectionAffordanceController.isFieldFrameMoving(previous: base, current: resizedW) == true)
    }

    /// HoverSuggestionsModel caps its in-memory cache at 64 entries so long
    /// login-item sessions never accumulate unbounded strings.
    @Test func hoverSuggestionsModel_capsResultsCacheAtMaxEntries() {
        let model = HoverSuggestionsModel()
        for i in 0..<(HoverSuggestionsModel.maxCacheEntries + 15) {
            let key = HoverSuggestionsModel.CacheKey(text: "key-\(i)", tone: .fixAndPolish, language: nil, screenContext: nil)
            model.storeCachedResult("val-\(i)", forKey: key)
        }
        #expect(model.resultsCache.count == HoverSuggestionsModel.maxCacheEntries)
    }

    @Test func hoverSuggestionsModel_doesNotReuseRewritesAcrossScreenContexts() {
        let model = HoverSuggestionsModel()
        let draft = "Check the knight shift schedule."
        let staffing = HoverSuggestionsModel.CacheKey(text: draft, tone: .fixAndPolish, language: nil,
                                                      screenContext: "Staffing for the night shift.")
        let unrelated = HoverSuggestionsModel.CacheKey(text: draft, tone: .fixAndPolish, language: nil,
                                                       screenContext: "Chess tournament this weekend.")
        model.storeCachedResult("Check the night shift schedule.", forKey: staffing)
        #expect(model.resultsCache[staffing] == "Check the night shift schedule.")
        #expect(model.resultsCache[unrelated] == nil)
    }

    /// Blank or whitespace-only replacement text must abort immediately in
    /// replaceText so an empty model response can never wipe user input.
    @Test func replaceText_abortsOnBlankReplacement() {
        AccessibilityService.shared.replaceText(
            in: nil,
            targetRange: CFRange(location: 0, length: 10),
            replacementText: "   \n  ",
            isSelection: true
        )
        #expect(AccessibilityService.shared.lastReplaceLog.first == "replaceText aborted: blank replacementText")
    }

    /// sanitizedGeneratedText strips <think>...</think> blocks and echoed
    /// triple-quote delimiters ("""...""" / '''...''') from model outputs.
    @Test func sanitizedGeneratedText_stripsThinkTagsAndTripleQuotes() {
        let withThink = "<think>\nLet me fix the typos.\n</think>\n\"\"\"Fixed sentence here.\"\"\""
        #expect(SuggestionsViewModel.sanitizedGeneratedText(withThink) == "Fixed sentence here.")

        let tripleSingle = "'''Another clean output.'''"
        #expect(SuggestionsViewModel.sanitizedGeneratedText(tripleSingle) == "Another clean output.")
    }

    @Test func sanitizedGeneratedText_stripsNestedModelQuotesWithoutRemovingOriginalQuotes() {
        let output = "\"\"Can you check ExampleKit?\"\""
        #expect(SuggestionsViewModel.sanitizedGeneratedText(output, original: "can you chek ExampleKit?") ==
                "Can you check ExampleKit?")
        let quoted = "\"Can you check ExampleKit?\""
        #expect(SuggestionsViewModel.sanitizedGeneratedText(quoted, original: quoted) == quoted)
    }

    /// Automatic field checks skip oversized inputs (> 4,000 chars) so Cmd+A
    /// in a large log or source file never triggers a heavy background check.
    @Test func scheduleCheck_skipsOversizedText() {
        let model = HoverSuggestionsModel()
        model.badgeCount = 2
        let huge = String(repeating: "a", count: HoverSuggestionsModel.maxAutoCheckCharacters + 10)
        model.scheduleCheck(paragraph: huge, offset: 0)
        #expect(model.isChecking == false)
        #expect(model.badgeCount == nil)
    }
}
