import Foundation
import Testing
@testable import Loki

// AccessibilityService is @MainActor, so its static helpers are main-actor isolated.
// Swift Testing (not XCTest) is used because this project builds with the
// Command Line Tools toolchain, which ships Testing.framework but no XCTest.
@MainActor
struct AccessibilityServiceTests {

    @Test func aDelayedPasteRequiresTheOriginalAppAndTheOriginalClipboardWrite() {
        #expect(AccessibilityService.canPostPaste(targetPID: 1101, frontmostPID: 1101, stagedChangeCount: 5, currentChangeCount: 5))
        #expect(!AccessibilityService.canPostPaste(targetPID: 1101, frontmostPID: 2202, stagedChangeCount: 5, currentChangeCount: 5))
        #expect(!AccessibilityService.canPostPaste(targetPID: 1101, frontmostPID: nil, stagedChangeCount: 5, currentChangeCount: 5))
        #expect(!AccessibilityService.canPostPaste(targetPID: 1101, frontmostPID: 1101, stagedChangeCount: 5, currentChangeCount: 6))
    }

    @Test func clipboardPasteOutcomeDistinguishesSentCopyAndRefusal() {
        #expect(AccessibilityService.pasteStageOutcome(
            canPost: true, keepOnClipboard: false, clipboardStillHasText: true
        ) == .posted, "a dispatched paste remains usable in editors without AX readback")
        #expect(AccessibilityService.pasteStageOutcome(
            canPost: false, keepOnClipboard: true, clipboardStillHasText: true
        ) == .copiedToClipboard)
        #expect(AccessibilityService.pasteStageOutcome(
            canPost: false, keepOnClipboard: true, clipboardStillHasText: true, isStillAllowed: false
        ) == .refused, "a canceled pending dictation restores the old clipboard instead of claiming it copied")
        #expect(AccessibilityService.pasteStageOutcome(
            canPost: false, keepOnClipboard: true, clipboardStillHasText: false
        ) == .refused)
        #expect(AccessibilityService.pasteStageOutcome(
            canPost: false, keepOnClipboard: false, clipboardStillHasText: true
        ) == .refused)
    }

    @Test func replacementPasteRequiresTheOriginalFocusedFieldAndSelection() {
        let valid = AccessibilityService.canPostReplacementPaste(
            targetPID: 1101, frontmostPID: 1101, focusedPID: 1101,
            sameElement: true, sourceMatches: true, selectionMatches: true,
            stagedChangeCount: 5, currentChangeCount: 5
        )
        #expect(valid)
        #expect(!AccessibilityService.canPostReplacementPaste(
            targetPID: 1101, frontmostPID: 1101, focusedPID: 1101,
            sameElement: false, sourceMatches: true, selectionMatches: true,
            stagedChangeCount: 5, currentChangeCount: 5
        ), "same-app focus movement must not authorize pasting into a sibling field")
        #expect(!AccessibilityService.canPostReplacementPaste(
            targetPID: 1101, frontmostPID: 1101, focusedPID: 1101,
            sameElement: true, sourceMatches: false, selectionMatches: true,
            stagedChangeCount: 5, currentChangeCount: 5
        ), "edits made after rewrite generation must remain untouched")
        #expect(!AccessibilityService.canPostReplacementPaste(
            targetPID: 1101, frontmostPID: 1101, focusedPID: 1101,
            sameElement: true, sourceMatches: true, selectionMatches: false,
            stagedChangeCount: 5, currentChangeCount: 5
        ))
        #expect(!AccessibilityService.canPostReplacementPaste(
            targetPID: 1101, frontmostPID: 1101, focusedPID: 2202,
            sameElement: true, sourceMatches: true, selectionMatches: true,
            stagedChangeCount: 5, currentChangeCount: 5
        ))
        #expect(!AccessibilityService.canPostReplacementPaste(
            targetPID: 1101, frontmostPID: 1101, focusedPID: 1101,
            sameElement: true, sourceMatches: true, selectionMatches: true,
            stagedChangeCount: 5, currentChangeCount: 6
        ))
    }

    @Test func quickSendRequiresTheCapturedAppFieldSourceSelectionAndClipboard() {
        let matching = AccessibilityService.canPostQuickSendPaste(
            targetPID: 1101, frontmostPID: 1101, focusedPID: 1101,
            sameElement: true, sourceMatches: true, selectionMatches: true,
            stagedChangeCount: 5, currentChangeCount: 5
        )
        #expect(matching)
        #expect(!AccessibilityService.canPostQuickSendPaste(
            targetPID: 1101, frontmostPID: 2202, focusedPID: 1101,
            sameElement: true, sourceMatches: true, selectionMatches: true,
            stagedChangeCount: 5, currentChangeCount: 5
        ), "a focus change to another app must never retarget dictated text")
        #expect(!AccessibilityService.canPostQuickSendPaste(
            targetPID: 1101, frontmostPID: 1101, focusedPID: 1101,
            sameElement: false, sourceMatches: true, selectionMatches: true,
            stagedChangeCount: 5, currentChangeCount: 5
        ), "a same-app field change must not receive a queued Quick Send paste")
        #expect(!AccessibilityService.canPostQuickSendPaste(
            targetPID: 1101, frontmostPID: 1101, focusedPID: 1101,
            sameElement: true, sourceMatches: false, selectionMatches: true,
            stagedChangeCount: 5, currentChangeCount: 5
        ), "edits made while the transcript was being prepared must be preserved")
        #expect(!AccessibilityService.canPostQuickSendPaste(
            targetPID: 1101, frontmostPID: 1101, focusedPID: 1101,
            sameElement: true, sourceMatches: true, selectionMatches: false,
            stagedChangeCount: 5, currentChangeCount: 5
        ))
        #expect(!AccessibilityService.canPostQuickSendPaste(
            targetPID: 1101, frontmostPID: 1101, focusedPID: 1101,
            sameElement: true, sourceMatches: true, selectionMatches: true,
            stagedChangeCount: 5, currentChangeCount: 6
        ))
    }

    @Test func voiceReleaseTargetNeverRedirectsToThePostCleanupForegroundApp() {
        #expect(AccessibilityService.voiceTargetActivation(
            capturedPID: 1101, frontmostPID: 1101, lokiPID: 9999, activateIfLokiFrontmost: false
        ) == .keepCurrentFocus)
        #expect(AccessibilityService.voiceTargetActivation(
            capturedPID: 1101, frontmostPID: 2202, lokiPID: 9999, activateIfLokiFrontmost: false
        ) == .refuse, "switching A→B after release must not send the transcript to B")
        #expect(AccessibilityService.voiceTargetActivation(
            capturedPID: 1101, frontmostPID: 9999, lokiPID: 9999, activateIfLokiFrontmost: true
        ) == .activateCapturedTarget, "manual Stop in Loki may resume its captured last editor")
        #expect(AccessibilityService.voiceTargetActivation(
            capturedPID: 1101, frontmostPID: 2202, lokiPID: 9999, activateIfLokiFrontmost: true
        ) == .refuse, "the manual fallback must not steal focus after another app comes forward")
    }

    @Test func noAXVoiceTargetPolicyDoesNotFallBackToGenericReactivation() {
        #expect(AccessibilityService.voiceTargetActivationPolicy(
            capturedPID: 1101, frontmostPID: 2202, lokiPID: 9999,
            activateIfLokiFrontmost: false
        ) == .refuse, "captured A→B is refused for no-AX paste; B must never receive the text")
        #expect(AccessibilityService.voiceTargetActivationPolicy(
            capturedPID: 1101, frontmostPID: 2202, lokiPID: 9999,
            activateIfLokiFrontmost: nil
        ) == nil, "ordinary Clipboard and Prompts routing keeps its generic activation policy")
    }

    @Test func replacementPasteRejectsAFieldChangedSinceRewriteCapture() {
        #expect(AccessibilityService.sourceMatchesCapturedValue(expected: "draft", current: "draft"))
        #expect(!AccessibilityService.sourceMatchesCapturedValue(expected: "draft", current: "draft edited"))
        #expect(AccessibilityService.sourceMatchesCapturedValue(expected: nil, current: "readable field"))
    }

    @Test func quickSendExpectedValueUsesExactUTF16Range() {
        #expect(AccessibilityService.quickSendExpectedValue(
            before: "draft", range: CFRange(location: 5, length: 0), insertedText: " dictated"
        ) == "draft dictated")
        #expect(AccessibilityService.quickSendExpectedValue(
            before: "🙂 draft", range: CFRange(location: 3, length: 5), insertedText: "dictated"
        ) == "🙂 dictated")
        #expect(AccessibilityService.quickSendExpectedValue(
            before: "", range: CFRange(location: 0, length: 0), insertedText: "dictated"
        ) == "dictated", "placeholder-aware empty composers start from an empty AX value")
        #expect(AccessibilityService.quickSendExpectedValue(
            before: "draft", range: CFRange(location: 5, length: 1), insertedText: "x"
        ) == nil)
        #expect(AccessibilityService.quickSendExpectedValue(
            before: "draft selected", range: CFRange(location: 6, length: 8), insertedText: "selected"
        ) == nil, "a posted event that leaves the field unchanged is not a Quick Send success")
    }

    @Test func quickSendReadbackRequiresTheReceiptFieldAndValueToRemainCurrent() {
        #expect(AccessibilityService.quickSendReturnIsAllowed(
            targetPID: 1101, frontmostPID: 1101, sameField: true,
            expectedValue: "draft dictated", actualValue: "draft dictated"
        ))
        #expect(!AccessibilityService.quickSendReturnIsAllowed(
            targetPID: 1101, frontmostPID: 2202, sameField: false,
            expectedValue: "draft dictated", actualValue: "draft dictated"
        ))
        #expect(!AccessibilityService.quickSendReturnIsAllowed(
            targetPID: 1101, frontmostPID: 1101, sameField: false,
            expectedValue: "draft dictated", actualValue: "draft dictated"
        ))
        #expect(!AccessibilityService.quickSendReturnIsAllowed(
            targetPID: 1101, frontmostPID: 1101, sameField: true,
            expectedValue: "draft dictated", actualValue: "draft dictated edited"
        ))
        #expect(!AccessibilityService.quickSendReturnIsAllowed(
            targetPID: 1101, frontmostPID: 1101, sameField: true,
            expectedValue: "draft dictated", actualValue: nil
        ), "a field without readable AX text cannot authorize Return")
    }

    @Test(arguments: [
        "https://example.com/docs?q=writing",
        "example.com/docs",
        "localhost:3000/",
        "[::1]:8080/",
        "chrome://settings",
        "about:blank",
        "file:///Users/alex/index.html"
    ])
    func browserAddress_recognizesURLsBrowsersMayDisplay(_ value: String) {
        #expect(AccessibilityService.isBrowserAddress(value))
    }

    @Test(arguments: ["", "correct this sentence", "search for example.com", "hello", "alex@example.com", "1.2", "https://"])
    func browserAddress_leavesSearchTextEligibleForWriting(_ value: String) {
        #expect(!AccessibilityService.isBrowserAddress(value))
    }

    @Test func browserAddressField_excludesWebEditorsAndOtherToolbarInputs() {
        #expect(AccessibilityService.isBrowserAddressField(
            ancestorRoles: ["AXGroup", "AXToolbar", "AXWindow"], identifier: nil,
            name: nil, usesChromiumToolbar: true
        ))
        #expect(AccessibilityService.isBrowserAddressField(
            ancestorRoles: ["AXToolbar", "AXWindow"], identifier: "WEB_BROWSER_ADDRESS_AND_SEARCH_FIELD",
            name: nil, usesChromiumToolbar: false
        ))
        #expect(!AccessibilityService.isBrowserAddressField(
            ancestorRoles: ["AXToolbar", "AXWebArea", "AXWindow"], identifier: "urlbar-input",
            name: "Address and search bar", usesChromiumToolbar: true
        ))
        #expect(!AccessibilityService.isBrowserAddressField(
            ancestorRoles: ["AXToolbar", "AXWindow"], identifier: nil,
            name: "Find in page", usesChromiumToolbar: false
        ))
    }

    @Test func automaticWritingSkipsCodeBuffersButKeepsProseFields() {
        #expect(AccessibilityService.isCodeEditorField(role: "AXTextArea", identifier: nil,
                                                       description: "Editor content;Press Alt+F1 for Accessibility Options"))
        #expect(AccessibilityService.isCodeEditorField(role: "AXTextArea", identifier: nil,
                                                       description: nil, title: "Editor content", inDeveloperApp: true))
        #expect(AccessibilityService.isCodeEditorField(role: "AXTextArea", identifier: nil,
                                                       description: "File contents", title: "Editor for Example.swift",
                                                       inDeveloperApp: true))
        #expect(AccessibilityService.isCodeEditorField(role: "AXTextArea", identifier: "SourceEditor", description: nil))
        #expect(AccessibilityService.isCodeEditorField(role: "AXTextArea", identifier: nil,
                                                       description: nil, classes: ["cm-content"], inDeveloperApp: true))
        #expect(!AccessibilityService.isCodeEditorField(role: "AXTextArea", identifier: nil,
                                                        description: "Write a note", classes: ["cm-content"]))
        #expect(!AccessibilityService.isCodeEditorField(role: "AXTextArea", identifier: "chat-input",
                                                        description: "Ask a question about this code"))
        #expect(!AccessibilityService.isCodeEditorField(role: "AXTextArea", identifier: nil,
                                                        description: "Compose a message", classes: ["editor", "textbox"]))
    }

    // MARK: - Sentence extraction

    @Test func writingIgnoresEmptyComposerHintsButKeepsTypedText() {
        let hint = "Work with Codex"
        let start = CFRange(location: 0, length: 0)
        #expect(AccessibilityService.isWritingPlaceholder(
            hint, placeholder: nil, characterCount: nil, selection: start, isCodex: true
        ))
        #expect(AccessibilityService.isWritingPlaceholder(
            "Write a message", placeholder: "Write a message", characterCount: 0, selection: start
        ))
        #expect(!AccessibilityService.isWritingPlaceholder(
            hint, placeholder: hint, characterCount: hint.utf16.count, selection: start, isCodex: true
        ))
        #expect(!AccessibilityService.isWritingPlaceholder(
            hint, placeholder: nil, characterCount: nil, selection: CFRange(location: 3, length: 0), isCodex: true
        ))
        #expect(!AccessibilityService.isWritingPlaceholder(
            hint, placeholder: nil, characterCount: nil, selection: start
        ))
    }

    /// Surgical replacement: only the sentence around the caret is rewritten,
    /// so neighbouring sentences must never be included in the extracted range.
    @Test func sentenceRange_caretInSecondSentence_returnsOnlySecondSentence() {
        let text = "First sentence here. Second one follows! Third stays put."
        let caret = (text as NSString).range(of: "Second").location + 3

        let (sentence, range) = AccessibilityService.sentenceRange(in: text, at: caret)

        #expect(sentence == "Second one follows!")
        #expect(range.location == 21)
        #expect(range.length == 19)
    }

    /// Splitting at "Mr." or "1.2" would send a fragment to the model and replace
    /// only part of the sentence, corrupting the text around the caret.
    @Test func sentenceRange_abbreviationAndDecimal_doNotSplitFirstSentence() {
        let text = "Mr. Smith paid 1.2 dollars. Done."
        let caret = (text as NSString).range(of: "paid").location

        let (sentence, range) = AccessibilityService.sentenceRange(in: text, at: caret)

        #expect(sentence == "Mr. Smith paid 1.2 dollars.")
        #expect(range.location == 0)
        #expect(range.length == 27)
    }

    /// A caret at the very start has nothing before it to scan; extraction must
    /// still return the first sentence instead of underflowing the index.
    @Test func sentenceRange_caretAtZero_returnsFirstSentence() {
        let text = "Hello world. Bye now"

        let (sentence, range) = AccessibilityService.sentenceRange(in: text, at: 0)

        #expect(sentence == "Hello world.")
        #expect(range.location == 0)
        #expect(range.length == 12)
    }

    /// AX can report a stale caret at or past the end of the text after an edit;
    /// the location must clamp to the text length rather than index out of bounds.
    @Test func sentenceRange_caretAtOrPastEnd_clampsAndReturnsLastSentence() {
        let text = "Hello world. Bye now"
        let length = (text as NSString).length

        let atEnd = AccessibilityService.sentenceRange(in: text, at: length)
        let pastEnd = AccessibilityService.sentenceRange(in: text, at: length + 500)

        #expect(atEnd.0 == "Bye now")
        #expect(atEnd.1.location == 13)
        #expect(atEnd.1.length == 7)
        #expect(pastEnd.0 == atEnd.0)
        #expect(pastEnd.1.location == atEnd.1.location)
        #expect(pastEnd.1.length == atEnd.1.length)
    }

    // MARK: - Coordinate flip

    /// AX reports Quartz coordinates (origin top-left) while NSWindow uses AppKit
    /// coordinates (origin bottom-left); without the flip the panel would appear
    /// mirrored to the opposite edge of the screen from the caret.
    @Test func flippedRect_knownRect_invertsYAgainstPrimaryHeight() {
        let axRect = CGRect(x: 100, y: 200, width: 50, height: 20)

        let flipped = AccessibilityService.flippedRect(axRect, primaryHeight: 1000)

        #expect(flipped == CGRect(x: 100, y: 780, width: 50, height: 20))
    }

    /// A caret at the top of the screen (AX y = 0) must land at the visible top in
    /// AppKit coordinates, i.e. its maxY equals the primary screen height.
    @Test func flippedRect_rectAtTopOfScreen_mapsToVisibleTop() {
        let axRect = CGRect(x: 40, y: 0, width: 2, height: 20)

        let flipped = AccessibilityService.flippedRect(axRect, primaryHeight: 1000)

        #expect(flipped.origin.y == 980)
        #expect(flipped.maxY == 1000)
    }

    /// Automatic checks iterate sentences one by one, so splitting must
    /// cover the whole text without gaps, overlaps, or an infinite loop,
    /// and keep abbreviations/decimals inside their sentence.
    @Test func sentences_splitsWholeTextWithRanges() {
        let text = "Mr. Smith paid 1.2 dollars. He left early! Did he? Yes"

        let parts = AccessibilityService.sentences(in: text)

        #expect(parts.map { $0.0 } == ["Mr. Smith paid 1.2 dollars.", "He left early!", "Did he?", "Yes"])
        #expect(parts.first?.1.location == 0)
        #expect(parts.last.map { $0.1.location + $0.1.length } == (text as NSString).length)
    }

    /// Slack/Chromium's Quill editor omits `\n` between `<p>` blocks in
    /// `kAXSelectedText` and `kAXSelectedTextRange` while keeping `\n` in
    /// `kAXValue`. Selection resolution must recover the true UTF-16 range
    /// and preserve newlines so replacements in Slack never truncate or shift.
    @Test func resolveSelection_reconcilesSlackMultiParagraphRanges() {
        let fullText = "First line has a tpyo.\nSecond line has brakdowns."

        // 1. Multi-paragraph Select-All in Slack: reportedRange omits the \n (length 48 vs 49).
        let allResolved = AccessibilityService.resolveSelection(
            in: fullText,
            reportedRange: CFRange(location: 0, length: 48),
            reportedText: "First line has a tpyo.Second line has brakdowns."
        )
        #expect(allResolved?.text == fullText)
        #expect(allResolved?.range.location == 0)
        #expect(allResolved?.range.length == 49)

        // 2. Selection on Line 2 in Slack: reportedRange is shifted by 1 due to preceding \n.
        let line2Resolved = AccessibilityService.resolveSelection(
            in: fullText,
            reportedRange: CFRange(location: 22, length: 26),
            reportedText: "Second line has brakdowns."
        )
        #expect(line2Resolved?.text == "Second line has brakdowns.")
        #expect(line2Resolved?.range.location == 23)
        #expect(line2Resolved?.range.length == 26)
    }

    /// In a document over `fieldScopeCap` (1500 UTF-16 units), a caret on a blank
    /// line after an unpunctuated heading or at the end after a trailing newline
    /// must return nil (opening interactive empty mode) instead of falling back
    /// to the entire document.
    @Test func caretTarget_blankLineInLongDocument_returnsNilInsteadOfFullText() {
        let body = String(repeating: "This is a normal sentence in the document. ", count: 50)
        let doc = "Introduction\n\n" + body + "\nThanks\n"
        #expect((doc as NSString).length > AccessibilityService.fieldScopeCap)

        // Caret on the blank line right after "Introduction\n"
        let blankLineLoc = ("Introduction\n" as NSString).length
        #expect(AccessibilityService.caretTarget(fullText: doc, location: blankLineLoc, scope: .field) == nil)

        // Caret at the very end after "Thanks\n"
        let endLoc = (doc as NSString).length
        #expect(AccessibilityService.caretTarget(fullText: doc, location: endLoc, scope: .field) == nil)

        // Short field (<1500 units) still returns the whole trimmed field.
        let shortDoc = "Introduction\n\nShort note here.\n"
        let shortTarget = AccessibilityService.caretTarget(fullText: shortDoc, location: blankLineLoc, scope: .field)
        #expect(shortTarget?.text == "Introduction\n\nShort note here.")
    }

    /// CJK sentence terminators (`。！？`) split long paragraphs into sentences,
    /// and an unpunctuated paragraph over `fieldScopeCap` returns empty rather
    /// than bypassing the cap.
    @Test func fieldScope_respectsCJKSentencesAndEnforcesCap() {
        let jaSentence = "今日は会議がありました。"
        let longJa = String(repeating: jaSentence, count: 200) // 2400 UTF-16 units
        let scoped = AccessibilityService.fieldScope(in: longJa, at: 50)
        #expect(scoped.0 == jaSentence)
        #expect(scoped.1.length == 12)

        let unpunctuated = String(repeating: "word, ", count: 400) // 2400 UTF-16 units
        let clamped = AccessibilityService.fieldScope(in: unpunctuated, at: 10)
        #expect(clamped.0.isEmpty)
        #expect(clamped.1.length == 0)
    }

    /// Read-only `AXTextArea`s (Terminal, Console, `<textarea readonly>`) must not
    /// be classified as editable when settable queries succeed with `false` and no
    /// `AXEditableAncestor` exists.
    @Test func isEditable_rejectsReadOnlyTextAreaAndAcceptsEditableOnes() {
        // Terminal / read-only NSTextView: AXTextArea, both settable queries false, no ancestor -> false
        #expect(!AccessibilityService.isEditable(
            role: "AXTextArea",
            isSecure: false,
            valueSettable: false,
            selectedTextSettable: false,
            hasEditableAncestor: false
        ))
        // Web contenteditable: not directly settable, but has AXEditableAncestor -> true
        #expect(AccessibilityService.isEditable(
            role: "AXTextArea",
            isSecure: false,
            valueSettable: false,
            selectedTextSettable: false,
            hasEditableAncestor: true
        ))
        // Electron before AX activation where settable queries fail (nil) -> role fallback true
        #expect(AccessibilityService.isEditable(
            role: "AXTextField",
            isSecure: false,
            valueSettable: nil,
            selectedTextSettable: nil,
            hasEditableAncestor: false
        ))
        // Secure field -> always false
        #expect(!AccessibilityService.isEditable(
            role: "AXTextField",
            isSecure: true,
            valueSettable: true,
            selectedTextSettable: true,
            hasEditableAncestor: true
        ))
    }

    /// `verifiedTargetRange` relocates a shifted target when the user typed
    /// before it, and returns nil when the target text was edited or deleted.
    @Test func verifiedTargetRange_relocatesOrRejectsStaleRange() {
        let original = "pls reveiw the deck"
        let unchanged = AccessibilityService.verifiedTargetRange(
            before: original,
            range: CFRange(location: 0, length: 19),
            expected: original
        )
        #expect(unchanged?.location == 0 && unchanged?.length == 19)

        let shifted = AccessibilityService.verifiedTargetRange(
            before: "please " + original,
            range: CFRange(location: 0, length: 19),
            expected: original
        )
        #expect(shifted?.location == 7 && shifted?.length == 19)

        let edited = AccessibilityService.verifiedTargetRange(
            before: "completely different text",
            range: CFRange(location: 0, length: 19),
            expected: original
        )
        #expect(edited == nil)
    }

    /// A generic clipboard paste has no captured field to revalidate.
    @Test func shouldPasteFallback_requiresMissingAXElement() {
        #expect(!AccessibilityService.shouldPasteFallback(hasElement: true))
        #expect(AccessibilityService.shouldPasteFallback(hasElement: false))
        #expect(AccessibilityService.blindPasteRestoreDelay >= AccessibilityService.pasteLandTimeout + 0.3)
    }

    /// ISSUE-026: "p.m." and a trailing-off "..." don't end the sentence, so
    /// hover suggestions rewrite the whole thought.
    @Test func sentences_keepTimesAndMidSentenceEllipsis() {
        #expect(AccessibilityService.sentences(in: "Meet at 5 p.m. tomorrow.").count == 1)
        #expect(AccessibilityService.sentences(in: "Wait... what?").count == 1)
        #expect(AccessibilityService.sentences(in: "I waited... Then I left.").count == 2)
    }
}
