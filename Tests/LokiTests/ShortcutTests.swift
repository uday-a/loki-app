import AppKit
import Carbon
import Testing
@testable import Loki

/// Rebindable shortcuts and the Right ⌥ gestures (tap / hold).
@MainActor
struct ShortcutTests {
    private func freshStore() -> (ShortcutStore, UserDefaults) {
        let suite = "loki.tests.shortcuts.\(UUID().uuidString)"
        let defaults = TestDefaults.make(suite)
        return (ShortcutStore(defaults: defaults), defaults)
    }

    /// Out of the box only Clipboard History (`⌥V`) is set; all other global
    /// shortcuts start unset (`"Not set"`) and the modifier gestures are on.
    @Test func defaults_matchDocumentedShortcuts() {
        let (store, _) = freshStore()
        #expect(store.display(.clipboard) == "⌥V")
        #expect(!store.isUnset(.clipboard))
        #expect(store.display(.rewrite) == "Not set")
        #expect(store.display(.rewriteAlt) == "Not set")
        #expect(store.display(.rephraseCard) == "Not set")
        #expect(store.display(.dictation) == "Not set")
        #expect(store.display(.keepAwake) == "Not set")
        #expect(store.display(.suggestions) == "Not set")
        #expect(store.display(.quickFix) == "Not set")
        #expect(store.rightOptionEnabled)
        #expect(store.writingGestureKey == .rightOption)
        #expect(store.voiceGestureKey == .rightCommand)
        #expect(ShortcutAction.allCases.allSatisfy { store.isDefault($0) })
    }

    @Test func clear_unsetsShortcutAndPersistsAcrossRelaunch() {
        let (store, defaults) = freshStore()
        store.clear(.clipboard)
        #expect(store.isUnset(.clipboard))
        #expect(store.display(.clipboard) == "Not set")
        #expect(store.activeCombo(.clipboard) == nil)
        #expect(!store.isDefault(.clipboard))

        let reloaded = ShortcutStore(defaults: defaults)
        #expect(reloaded.isUnset(.clipboard))
        #expect(reloaded.display(.clipboard) == "Not set")

        reloaded.reset(.clipboard)
        #expect(!reloaded.isUnset(.clipboard))
        #expect(reloaded.display(.clipboard) == "⌥V")
        #expect(reloaded.isDefault(.clipboard))
    }

    @Test func warning_detectsSystemAndRegistrationConflicts() {
        let (store, _) = freshStore()
        // Spotlight (⌘Space) triggers a macOS conflict warning
        let spotlight = KeyCombo(keyCode: 49, modifiers: UInt32(cmdKey), key: "Space")
        store.set(spotlight, for: .rewrite)
        #expect(store.warning(for: .rewrite)?.contains("Spotlight") == true)

        // Window Fill (⌃⌥F) triggers a macOS conflict warning
        let windowFill = KeyCombo(keyCode: 3, modifiers: UInt32(controlKey | optionKey), key: "F")
        store.set(windowFill, for: .quickFix)
        #expect(store.warning(for: .quickFix)?.contains("Window Fill") == true)

        // Carbon registration failure surfaces a clear warning
        store.set(ShortcutAction.rewrite.defaultCombo, for: .rewrite)
        store.registrationFailed.insert(.rewrite)
        #expect(store.warning(for: .rewrite)?.contains("already in use") == true)

        // Unset shortcuts never show a warning
        store.clear(.rewrite)
        #expect(store.warning(for: .rewrite) == nil)
    }

    @Test func modifierTriggerKeys_persistAndResetAll() {
        let (store, defaults) = freshStore()
        store.writingGestureKey = .leftOption
        store.voiceGestureKey = .fn
        let reloaded = ShortcutStore(defaults: defaults)
        #expect(reloaded.writingGestureKey == .leftOption)
        #expect(reloaded.voiceGestureKey == .fn)

        reloaded.resetAll()
        #expect(reloaded.writingGestureKey == .rightOption)
        #expect(reloaded.voiceGestureKey == .rightCommand)
    }

    /// A recorded shortcut survives a relaunch; Reset brings the default back
    /// and clears the saved override.
    @Test func override_persistsAndResets() {
        let (store, defaults) = freshStore()
        let custom = KeyCombo(keyCode: 40, modifiers: UInt32(controlKey | optionKey), key: "K")
        store.set(custom, for: .rewrite)
        #expect(ShortcutStore(defaults: defaults).activeCombo(.rewrite) == custom)
        #expect(!store.isDefault(.rewrite))

        store.reset(.rewrite)
        #expect(ShortcutStore(defaults: defaults).display(.rewrite) == "Not set")
        #expect(defaults.data(forKey: "shortcut.rewrite") == nil)
    }

    /// Two actions on one combo would make one of them dead, so it is refused.
    @Test func conflict_isDetected() {
        let (store, _) = freshStore()
        #expect(store.conflict(for: ShortcutAction.clipboard.defaultCombo, excluding: .rewrite) == .clipboard)
        #expect(store.conflict(for: ShortcutAction.clipboard.defaultCombo, excluding: .clipboard) == nil)
    }

    /// A global shortcut without ⌘/⌥/⌃ would fire on ordinary typing.
    @Test func plainKeysAreNotValidGlobalShortcuts() {
        #expect(!KeyCombo(keyCode: 0, modifiers: 0, key: "A").isValidGlobalShortcut)
        #expect(!KeyCombo(keyCode: 0, modifiers: UInt32(shiftKey), key: "A").isValidGlobalShortcut)
        #expect(KeyCombo(keyCode: 0, modifiers: UInt32(cmdKey), key: "A").isValidGlobalShortcut)
        #expect(KeyCombo(keyCode: 122, modifiers: 0, key: "F1").isValidGlobalShortcut)
    }

    /// Popup routing follows the active registered combo. Missing combos (unset,
    /// disabled, or registration-failed) must leave Option characters available.
    @Test func popupShortcutMatcherUsesRegisteredCombosAndPreservesOptionText() {
        let clipboard = ShortcutAction.clipboard.defaultCombo
        #expect(ShortcutStore.matchesRegisteredShortcut(clipboard, keyCode: 9, flags: .maskAlternate))
        #expect(!ShortcutStore.matchesRegisteredShortcut(clipboard, keyCode: 9, flags: .maskCommand))
        #expect(!ShortcutStore.matchesRegisteredShortcut(nil, keyCode: 9, flags: .maskAlternate))

        let prompts = ShortcutAction.prompts.defaultCombo
        #expect(ShortcutStore.matchesOtherRegisteredPopupShortcut(
            candidate: .prompts,
            combo: prompts,
            keyCode: 35,
            flags: .maskAlternate,
            excluding: .clipboard
        ))
        #expect(!ShortcutStore.matchesOtherRegisteredPopupShortcut(
            candidate: .prompts,
            combo: prompts,
            keyCode: 35,
            flags: .maskAlternate,
            excluding: .prompts
        ))
        let customLayout = KeyCombo(keyCode: 46, modifiers: UInt32(controlKey | optionKey), key: "M")
        #expect(ShortcutStore.matchesRegisteredShortcut(
            customLayout,
            keyCode: 46,
            flags: [.maskControl, .maskAlternate]
        ))
        #expect(!ShortcutStore.matchesRegisteredShortcut(nil, keyCode: 9, flags: .maskAlternate))

        #expect(ClipboardPopupController.keyAction(keyCode: 9, flags: .maskAlternate, characters: "√") == .type("√"))
        #expect(PromptsPopupController.keyAction(keyCode: 9, flags: .maskAlternate, characters: "√") == .type("√"))
        #expect(WindowSnapHUDController.keyAction(keyCode: 9, flags: .maskAlternate, characters: "v") == .passThrough)
    }

    @Test func labelsAndModifierOrder() {
        #expect(KeyCombo.label(keyCode: 49, characters: " ") == "Space")
        #expect(KeyCombo.label(keyCode: 40, characters: "k") == "K")
        #expect(KeyCombo.carbonModifiers([.command, .option]) == UInt32(cmdKey | optionKey))
        #expect(KeyCombo(keyCode: 40, modifiers: UInt32(cmdKey | controlKey | optionKey | shiftKey), key: "K").display == "⌃⌥⇧⌘K")
    }

    /// Tap opens suggestions; holding past the threshold is push-to-talk and
    /// its release ends dictation (never also a tap); ⌥ used as a modifier is neither.
    @Test func rightOptionGestures_tapHoldAndModifierUse() {
        var tap = TapHoldDetector()
        tap.keyDown(at: 10.0)
        let early = tap.holdTimerFired(at: 10.1)
        let quick = tap.keyUp(at: 10.15)
        #expect(!early && quick == .tap)

        var hold = TapHoldDetector()
        hold.keyDown(at: 1.0)
        let started = hold.holdTimerFired(at: 1.36)
        hold.interrupt()                        // typing while holding keeps recording
        let released = hold.keyUp(at: 4.0)
        #expect(started && released == .holdEnded)

        var modifier = TapHoldDetector()
        modifier.keyDown(at: 2.0)
        modifier.interrupt()                    // ⌥+key (typing é)
        let lateTimer = modifier.holdTimerFired(at: 2.4)
        let usedAsModifier = modifier.keyUp(at: 2.5)
        #expect(!lateTimer && usedAsModifier == .none)

        var slow = TapHoldDetector()
        slow.keyDown(at: 3.0)
        let slowRelease = slow.keyUp(at: 3.6)   // held long but timer never ran
        #expect(slowRelease == .none)
    }

    /// Hold Right ⌘ = push-to-talk: capture starts at key-down (first word
    /// kept), the pill shows at the threshold, release inserts.
    @Test func voiceGesture_holdTalksUntilRelease() {
        var g = VoiceKeyGesture()
        let down = g.keyDown(at: 1.0, dictating: false)
        let early = g.holdTimerFired(at: 1.1)
        let hold = g.holdTimerFired(at: 1.26)
        let up = g.keyUp(at: 4.0)
        #expect(down == .startSilently)
        #expect(early == .none)
        #expect(hold == .showHold)
        #expect(up == .finish)
    }

    /// Double-tap = hands-free; the silent capture from the first tap carries
    /// on (no discard between taps), and the next tap finishes.
    @Test func voiceGesture_doubleTapIsHandsFree_tapFinishes() {
        var g = VoiceKeyGesture()
        let first = g.keyDown(at: 1.0, dictating: false)
        let firstUp = g.keyUp(at: 1.08)
        let second = g.keyDown(at: 1.25, dictating: false)
        let secondUp = g.keyUp(at: 1.32)
        let expired = g.doubleTapWindowExpired(at: 2.0)       // stale timer from the first tap
        let stop = g.keyDown(at: 9.0, dictating: true)
        let stopUp = g.keyUp(at: 9.1)
        #expect(first == .startSilently)
        #expect(firstUp == .none)
        #expect(second == .startHandsFree)
        #expect(secondUp == .none)
        #expect(expired == .none)
        #expect(stop == .finish)
        #expect(stopUp == .none)
    }

    /// A lone tap must not leave the mic running: once the double-tap window
    /// passes, the silent capture is dropped.
    @Test func voiceGesture_loneTapIsDiscarded() {
        var g = VoiceKeyGesture()
        _ = g.keyDown(at: 1.0, dictating: false)
        _ = g.keyUp(at: 1.1)
        let tooSoon = g.doubleTapWindowExpired(at: 1.3)
        let expired = g.doubleTapWindowExpired(at: 1.46)
        #expect(tooSoon == .none)
        #expect(expired == .discard)
    }

    /// Right ⌘ is a modifier people use all day (⌘C, ⌘Tab): another key drops
    /// the silent capture and never starts dictation.
    @Test func voiceGesture_commandShortcutDiscards() {
        var g = VoiceKeyGesture()
        _ = g.keyDown(at: 1.0, dictating: false)
        let shortcut = g.interrupt()
        let lateHold = g.holdTimerFired(at: 1.4)
        #expect(shortcut == .discard)
        #expect(lateHold == .none)
    }

    /// Two slow taps are two lone taps, not hands-free; and if a hands-free
    /// dictation was ended elsewhere (Done button), the next press starts fresh
    /// instead of "stopping" nothing.
    @Test func voiceGesture_slowTapsAndEndedHandsFreeStartFresh() {
        var g = VoiceKeyGesture()
        _ = g.keyDown(at: 1.0, dictating: false)
        _ = g.keyUp(at: 1.1)
        let slow = g.keyDown(at: 2.0, dictating: false)
        #expect(slow == .startSilently)

        var h = VoiceKeyGesture()
        _ = h.keyDown(at: 1.0, dictating: false)
        _ = h.keyUp(at: 1.1)
        _ = h.keyDown(at: 1.3, dictating: false)              // hands-free
        _ = h.keyUp(at: 1.35)
        let afterDone = h.keyDown(at: 5.0, dictating: false)  // ended by the Done button meanwhile
        #expect(afterDone == .startSilently)
    }

    /// Right ⌥: a double tap fixes in place; a single tap shows suggestions
    /// only once the double-tap window has passed, so the two never both fire.
    @Test func doubleTap_singleWaitsForWindow_doubleFiresOnce() {
        var d = DoubleTapDetector()
        let first = d.tap(at: 1.0)
        let second = d.tap(at: 1.3)
        let staleTimer = d.windowExpired(at: 1.4)
        #expect(first == .none)
        #expect(second == .double)
        #expect(staleTimer == .none)

        var s = DoubleTapDetector()
        _ = s.tap(at: 1.0)
        let tooSoon = s.windowExpired(at: 1.2)
        let single = s.windowExpired(at: 1.36)
        let slowSecond = s.tap(at: 2.0)
        #expect(tooSoon == .none)
        #expect(single == .single)
        #expect(slowSecond == .none)
    }

    /// ⌥ used as a modifier between taps (⌥←, typing a special character)
    /// must not trigger suggestions or a fix.
    @Test func doubleTap_interruptCancels() {
        var d = DoubleTapDetector()
        _ = d.tap(at: 1.0)
        d.interrupt()
        let expired = d.windowExpired(at: 1.5)
        let next = d.tap(at: 1.6)
        #expect(expired == .none)
        #expect(next == .none)
    }

    /// "Replace when there are errors": correct text is left untouched (no
    /// rewrite of good text, no history noise), and a chatbot-style answer
    /// never replaces what the user wrote.
    @Test func quickFix_onlyAppliesRealCorrections() {
        #expect(SelectionAffordanceController.isMeaningfulFix("I don't know where it is.", of: "i dont know were it is"))
        #expect(!SelectionAffordanceController.isMeaningfulFix("The build is green.", of: "The build is green."))
        #expect(!SelectionAffordanceController.isMeaningfulFix("The build  is green.\n", of: "The build is green."))
        #expect(!SelectionAffordanceController.isMeaningfulFix("", of: "teh build"))
        #expect(!SelectionAffordanceController.isMeaningfulFix(
            "Sure! Here is a corrected version of your message, along with some tips on writing clearer status updates for your team.",
            of: "build is gren"))
    }

    @Test func quickFixCanRecoverOnlyCorroboratedContractions() {
        let original = "IT;S late;  we;re unsure and it;s"
        #expect(ProofreadingFormat.restoringContractions(in: original, from: "It's late and it's ready.") ==
                "IT'S late;  we;re unsure and it's")
        #expect(ProofreadingFormat.restoringContractions(in: "wait; see", from: "We'll see.") == nil)
        #expect(ProofreadingFormat.restoringContractions(in: "he;s", from: "She's ready.") == nil)
    }

    /// Duplicate in Slack: a second quick fix started while the first was in
    /// flight (or right after it replaced) read Chromium's stale text and
    /// pasted again. Only one runs at a time, with a 1 s cooldown.
    @Test func quickFix_singleFlightWithCooldown() {
        let t0 = Date()
        #expect(SelectionAffordanceController.mayStartQuickFix(inFlight: false, lastReplacedAt: .distantPast, now: t0))
        #expect(!SelectionAffordanceController.mayStartQuickFix(inFlight: true, lastReplacedAt: .distantPast, now: t0))
        #expect(!SelectionAffordanceController.mayStartQuickFix(inFlight: false, lastReplacedAt: t0, now: t0.addingTimeInterval(0.4)))
        #expect(SelectionAffordanceController.mayStartQuickFix(inFlight: false, lastReplacedAt: t0, now: t0.addingTimeInterval(1.1)))
    }

    /// Gemma escapes Markdown ("reference\_date"); the backslash was pasted
    /// into Slack. Escapes before punctuation go; a path's backslash stays.
    @Test func sanitizer_dropsMarkdownEscapes_keepsPaths() {
        #expect(SuggestionsViewModel.sanitizedGeneratedText(#"Where do we want this reference\_date?"#)
                == "Where do we want this reference_date?")
        #expect(SuggestionsViewModel.sanitizedGeneratedText(#"Ship it \*today\* \(not tomorrow\)."#)
                == "Ship it *today* (not tomorrow).")
        #expect(SuggestionsViewModel.sanitizedGeneratedText(#"Open C:\Users\uday\notes.txt"#)
                == #"Open C:\Users\uday\notes.txt"#)
    }

    /// One scope rule for Writing: no selection = the whole field (Slack
    /// message, email reply), so a fix covers everything typed, not just the
    /// sentence the caret happens to be in. The field's own leading/trailing
    /// whitespace stays out so a replace doesn't eat a trailing newline.
    @Test func fieldScope_shortFieldIsWholeText() {
        let text = "  sorry not following. where do we want this reference_date?\n"
        let (scope, range) = AccessibilityService.fieldScope(in: text, at: 10)
        #expect(scope == "sorry not following. where do we want this reference_date?")
        #expect(range.location == 2 && range.length == (scope as NSString).length)
    }

    /// Long fields (a document, a long email) use the paragraph at the caret:
    /// a 2B model on thousands of characters is slow and drops content.
    @Test func fieldScope_longFieldUsesParagraphAtCaret() {
        let filler = String(repeating: "Earlier paragraph text that is long. ", count: 50)   // > 1500
        let text = filler + "\nteh deploy is done. can u check it\n" + filler
        let caret = (filler as NSString).length + 5
        let (scope, range) = AccessibilityService.fieldScope(in: text, at: caret)
        #expect(scope == "teh deploy is done. can u check it")
        #expect((text as NSString).substring(with: NSRange(location: range.location, length: range.length)) == scope)
    }

    /// A single paragraph longer than the cap falls back to the sentence.
    @Test func fieldScope_hugeParagraphFallsBackToSentence() {
        let text = String(repeating: "Lots of words here. ", count: 100) + "this one has a typo teh."
        let (scope, _) = AccessibilityService.fieldScope(in: text, at: (text as NSString).length - 3)
        #expect(scope == "this one has a typo teh.")
    }

    /// "Today N" and the 7-day bars are shown as real activity, so counts
    /// must bucket by calendar day (not 24 h windows), newest last, and
    /// ignore anything older than the window.
    @Test func activity_dailyCountsBucketByCalendarDay() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let now = cal.date(from: DateComponents(year: 2026, month: 10, day: 23, hour: 9))!
        let dates = [
            now,                                                        // today
            cal.date(byAdding: .hour, value: -10, to: now)!,            // yesterday 23:00
            cal.date(byAdding: .day, value: -1, to: now)!,              // yesterday
            cal.date(byAdding: .day, value: -6, to: now)!,              // first day in the window
            cal.date(byAdding: .day, value: -7, to: now)!,              // outside
        ]
        let counts = ActivityTile.dailyCounts(dates, days: 7, now: now, calendar: cal)
        #expect(counts == [1, 0, 0, 0, 0, 2, 1])
    }

    /// The rephrase card may take keyboard focus only for a click inside an
    /// editable text field (the Original). Buttons and labels must not, or the
    /// card steals focus from the host editor again (ISSUE-009).
    @MainActor
    @Test func rephraseCard_takesFocusOnlyForTextFieldClicks() {
        let editable = NSTextField(string: "270")
        editable.isEditable = true
        let label = NSTextField(labelWithString: "Original")
        let button = NSButton(title: "Apply", target: nil, action: nil)
        let container = NSView()
        let inner = NSView()
        container.addSubview(editable)
        editable.addSubview(inner)                     // e.g. the field editor's subviews
        #expect(KeyablePanel.isTextInput(editable))
        #expect(KeyablePanel.isTextInput(inner))
        #expect(KeyablePanel.isTextInput(NSTextView()))
        #expect(!KeyablePanel.isTextInput(label))
        #expect(!KeyablePanel.isTextInput(button))
        #expect(!KeyablePanel.isTextInput(container))
    }

    /// While the Right ⌥ suggestion list is open, Return and Escape belong to
    /// it: a leaked Return sends the Slack message underneath, a leaked Escape
    /// closes its sheet. Every other key still reaches the app.
    @Test func hoverList_claimsReturnAndEscapeOnly() {
        #expect(SelectionAffordanceController.hoverKeyAction(keyCode: 53) == .close)
        #expect(SelectionAffordanceController.hoverKeyAction(keyCode: 36) == .applyDefault)
        #expect(SelectionAffordanceController.hoverKeyAction(keyCode: 76) == .applyDefault)
        for other: Int64 in [0, 9, 48, 49, 51, 123, 124] {           // A V Tab Space ⌫ ← →
            #expect(SelectionAffordanceController.hoverKeyAction(keyCode: other) == nil, "key \(other)")
        }
    }

    /// The suggestion list "opened by itself" in Slack: the floating icon moves
    /// as the message box grows and landed under a resting pointer, which was
    /// read as a hover. Only real pointer movement counts.
    @Test func hover_requiresPointerMovementSinceIconAppeared() {
        let rest = CGPoint(x: 900, y: 120)
        #expect(!SelectionAffordanceController.isRealHover(pointerNow: rest, pointerAtShow: rest))
        #expect(!SelectionAffordanceController.isRealHover(pointerNow: CGPoint(x: 901, y: 121), pointerAtShow: rest))  // jitter
        #expect(SelectionAffordanceController.isRealHover(pointerNow: CGPoint(x: 910, y: 120), pointerAtShow: rest))
        #expect(SelectionAffordanceController.isRealHover(pointerNow: rest, pointerAtShow: nil))
    }

    /// The floating icon sits at a corner of the box you see. A text element in
    /// Notes/TextEdit/Mail is as tall as the document; its corner is off-screen,
    /// so the field is clipped to the scroll view and window first. A small
    /// field fully inside them (Slack's composer) is unchanged.
    @Test func iconAnchor_usesTheVisiblePartOfTheField() {
        let docElement = CGRect(x: 100, y: 120, width: 600, height: 4000)    // whole document
        let scroll = CGRect(x: 100, y: 120, width: 600, height: 500)          // what you see
        let window = CGRect(x: 80, y: 60, width: 660, height: 600)
        #expect(AccessibilityService.visibleFieldRect(element: docElement, scrollArea: scroll, window: window)
                == CGRect(x: 100, y: 120, width: 600, height: 500))

        let composer = CGRect(x: 300, y: 700, width: 500, height: 40)
        let pageScroll = CGRect(x: 0, y: 0, width: 1200, height: 900)
        #expect(AccessibilityService.visibleFieldRect(element: composer, scrollArea: pageScroll, window: pageScroll) == composer)

        // Clipping that leaves a sliver keeps the element (better than nothing).
        let offscreen = CGRect(x: 100, y: 1000, width: 600, height: 300)
        #expect(AccessibilityService.visibleFieldRect(element: offscreen, scrollArea: scroll, window: nil) == offscreen)
    }

    /// ⌥K must not shadow another default (one of them would go dead), and
    /// it has its own Carbon ID, so the handler toggles Keep Awake instead
    /// of falling through to the rewrite.
    @Test func keepAwake_hasItsOwnComboAndID() {
        let others = ShortcutAction.allCases.filter { $0 != .keepAwake }
        #expect(!others.map(\.defaultCombo).contains(ShortcutAction.keepAwake.defaultCombo))
        #expect(!others.map(\.hotKeyID).contains(ShortcutAction.keepAwake.hotKeyID))
        #expect(Set(ShortcutAction.allCases.map(\.hotKeyID)).count == ShortcutAction.allCases.count)
    }

    /// Calling `stopWhenReleased()` from inside `KeyConsumerTap`'s own key-down
    /// handler (e.g. pressing Return in the clipboard popup) must keep that key
    /// in `consumedDown` so its auto-repeats and key-up are swallowed until released.
    @MainActor
    @Test func keyConsumerTap_stopWhenReleasedInsideHandlerSwallowsUntilKeyUp() {
        var tap: KeyConsumerTap!
        tap = KeyConsumerTap { keyCode, _, _, _ in
            if keyCode == 36 {
                tap.stopWhenReleased()
                return true
            }
            return false
        }
        #expect(tap.processEvent(isKeyUp: false, keyCode: 36, flags: [], characters: "\r", isRepeat: false))
        #expect(tap.isStopping)
        #expect(tap.consumedDown.contains(36))
        // Auto-repeat while still held is swallowed:
        #expect(tap.processEvent(isKeyUp: false, keyCode: 36, flags: [], characters: "\r", isRepeat: true))
        // Key-up is swallowed and finishes stopping:
        #expect(tap.processEvent(isKeyUp: true, keyCode: 36, flags: [], characters: "", isRepeat: false))
        #expect(!tap.isStopping)
        #expect(tap.consumedDown.isEmpty)
    }

    /// During popup switching, the registered shortcut's down/up passes
    /// through while previously consumed search keys stay swallowed.
    @MainActor
    @Test func keyConsumerTap_handoffPassesCurrentKeyAndPreservesConsumedKeys() {
        var tap: KeyConsumerTap!
        tap = KeyConsumerTap { keyCode, _, _, _ in
            guard keyCode == 9 else { return true }
            tap.stopWhenReleased(passingActiveKeyThrough: true)
            return false
        }
        tap.consumedDown.insert(0) // a search key is still held

        #expect(!tap.processEvent(isKeyUp: false, keyCode: 9, flags: .maskAlternate, characters: "v", isRepeat: false))
        #expect(tap.isStopping)
        #expect(tap.consumedDown == [0])
        #expect(!tap.processEvent(isKeyUp: true, keyCode: 9, flags: [], characters: "", isRepeat: false))
        #expect(tap.isStopping)
        #expect(tap.processEvent(isKeyUp: false, keyCode: 0, flags: [], characters: "a", isRepeat: true))
        #expect(tap.processEvent(isKeyUp: true, keyCode: 0, flags: [], characters: "", isRepeat: false))
        #expect(!tap.isStopping)
        #expect(tap.consumedDown.isEmpty)
    }

    /// `AppDelegate.buildMainMenu()` must include standard Edit/Window actions
    /// so Cmd+V/C/X/A/Z and Cmd+W/Q work in every Loki text field.
    @MainActor
    @Test func mainMenu_includesStandardEditAndWindowActions() {
        let menu = AppDelegate.buildMainMenu()
        let actions = menu.items
            .compactMap(\.submenu)
            .flatMap(\.items)
            .compactMap(\.action)
        #expect(actions.contains(#selector(NSText.paste(_:))))
        #expect(actions.contains(#selector(NSText.copy(_:))))
        #expect(actions.contains(#selector(NSText.cut(_:))))
        #expect(actions.contains(#selector(NSText.selectAll(_:))))
        #expect(actions.contains(Selector(("undo:"))))
        #expect(actions.contains(#selector(NSWindow.performClose(_:))))
        #expect(actions.contains(#selector(NSApplication.terminate(_:))))
    }
}
