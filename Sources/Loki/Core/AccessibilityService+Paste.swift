@preconcurrency import ApplicationServices
import AppKit
import Foundation
import os

extension AccessibilityService {
    /// How long ⌘V waits for the target app to take focus. An app doesn't say
    /// when it is ready for keys; the paste is checked again when the wait ends.
    static let focusSettleDelay: TimeInterval = 0.08

    // MARK: - Clipboard Simulation Fallback

    /// Copies every pasteboard item's types and data so the clipboard can be restored losslessly.
    static func snapshotPasteboard(_ pb: NSPasteboard) -> [NSPasteboardItem] {
        guard let items = pb.pasteboardItems else { return [] }
        return items.compactMap { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) {
                    copy.setData(data, forType: type)
                }
            }
            return copy.types.isEmpty ? nil : copy
        }
    }

    static func restorePasteboard(_ pb: NSPasteboard, snapshot: [NSPasteboardItem]) {
        pb.clearContents()
        if !snapshot.isEmpty {
            pb.writeObjects(snapshot)
        }
    }

    public func captureSelectedTextViaClipboard() -> String? {
        captureSelectionPasteboard()?.text
    }

    func captureSelectionPasteboard(shouldCopy: @MainActor () -> Bool = { true })
        -> WritingSelectionCopy? {
        willBorrowPasteboard?()
        isCapturingSelection = true
        defer { isCapturingSelection = false }
        let pb = NSPasteboard.general
        let snapshot = Self.snapshotPasteboard(pb)
        let previousCount = pb.changeCount
        let restoringOurPaste = pendingPasteboardSnapshot != nil && previousCount == lastOwnPasteboardChangeCount

        // Simulate Cmd+C
        guard simulateKeyEvent(keyCode: KeyboardLayout.keyCode(for: "c", ansi: 8), flags: .maskCommand,
                               shouldPost: shouldCopy) else { return nil }

        // Bounded poll for the pasteboard to update (~250ms total for Electron/browsers),
        // yielding to the run loop between checks instead of blocking the main thread.
        let deadline = Date().addingTimeInterval(0.25)
        while pb.changeCount == previousCount && Date() < deadline {
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.005))
        }

        guard pb.changeCount != previousCount else { return nil }
        let text = pb.string(forType: .string)
        let html = pb.string(forType: .html) ?? pb.data(forType: .html).flatMap { String(data: $0, encoding: .utf8) }
        let rtf = pb.data(forType: .rtf)
        let slack = pb.data(forType: SlackRichDraft.pasteboardType)
        Self.restorePasteboard(pb, snapshot: snapshot)
        lastRestoreChangeCount = pb.changeCount
        if restoringOurPaste { lastOwnPasteboardChangeCount = pb.changeCount }
        return text.map { WritingSelectionCopy(text: $0, html: html, rtf: rtf, chromium: slack) }
    }

    /// True when the target app's focused element is an editable, non-secure
    /// text field (false also when the app doesn't expose focus to AX).
    public func hasFocusedEditableField() -> Bool {
        guard let app = resolveTargetApp() else { return false }
        let pid = app.processIdentifier
        guard !Self.isBackedOff(pid: pid, now: Date(), table: unresponsiveUntil) else { return false }
        let appElement = AXUIElementCreateApplication(pid)
        guard let element = focusedElement(of: appElement, pid: pid) else { return false }
        return Self.isEditableElement(element)
    }

    /// `keepOnClipboard`: leave `text` on the clipboard afterwards instead of
    /// restoring the previous contents (used when the paste can't be verified).
    /// `targetPID`: paste into exactly that app (the clipboard popup's), even
    /// an accessory app like a launcher that `resolveTargetApp` would skip.
    public func pasteViaClipboard(text: String, keepOnClipboard: Bool = false, targetPID: pid_t? = nil,
                                  isStillAllowed: @escaping @MainActor () -> Bool = { true },
                                  completion: (@MainActor (ClipboardPasteOutcome) -> Void)? = nil) {
        stageClipboardPaste(text: text, keepOnClipboard: keepOnClipboard, targetPID: targetPID,
                            quickSendTarget: nil,
                            isStillAllowed: isStillAllowed) { outcome, _ in completion?(outcome) }
    }

    func pasteViaClipboard(text: String, targetApp: NSRunningApplication,
                           completion: @escaping @MainActor (ClipboardPasteOutcome) -> Void) {
        stageClipboardPaste(text: text, keepOnClipboard: false, targetPID: nil,
                            targetApp: targetApp, quickSendTarget: nil) { outcome, _ in completion(outcome) }
    }

    /// Uses the ordinary paste path, pinned to the captured field, and returns
    /// a receipt only when that exact field reads back the intended value.
    func pasteViaClipboardVerified(text: String, keepOnClipboard: Bool,
                                   target: QuickSendPasteTarget,
                                   isStillAllowed: @escaping @MainActor () -> Bool,
                                   completion: @escaping @MainActor (ClipboardPasteOutcome, QuickSendPasteReceipt?) -> Void) {
        stageClipboardPaste(text: text, keepOnClipboard: keepOnClipboard, targetPID: nil,
                            quickSendTarget: target, isStillAllowed: isStillAllowed,
                            completion: completion)
    }

    func pasteVoiceTranscript(_ text: String, keepOnClipboard: Bool, target: VoiceReleaseTarget,
                              preserveClipboardIfUnchangedSince: Int?,
                              isStillAllowed: @escaping @MainActor () -> Bool,
                              completion: @escaping @MainActor (ClipboardPasteOutcome) -> Void) {
        stageClipboardPaste(text: text, keepOnClipboard: keepOnClipboard, targetPID: target.processIdentifier,
                            targetApp: target.application, quickSendTarget: nil,
                            activateIfLokiFrontmost: target.activateIfLokiFrontmost,
                            preserveClipboardIfUnchangedSince: preserveClipboardIfUnchangedSince,
                            isStillAllowed: isStillAllowed) { outcome, _ in completion(outcome) }
    }

    private func stageClipboardPaste(text: String, keepOnClipboard: Bool, targetPID: pid_t?,
                                     targetApp: NSRunningApplication? = nil,
                                     quickSendTarget: QuickSendPasteTarget?,
                                     activateIfLokiFrontmost: Bool? = nil,
                                     preserveClipboardIfUnchangedSince: Int? = nil,
                                     isStillAllowed: @escaping @MainActor () -> Bool = { true },
                                     completion: (@MainActor (ClipboardPasteOutcome, QuickSendPasteReceipt?) -> Void)?) {
        let target: NSRunningApplication?
        if let quickSendTarget {
            target = quickSendTarget.application
        } else if let targetApp {
            target = targetApp
        } else if activateIfLokiFrontmost == nil {
            target = resolvePasteTarget(targetPID)
        } else {
            target = nil
        }
        guard target != nil || keepOnClipboard else {
            completion?(.refused, nil)
            return
        }
        guard target?.isTerminated != true || keepOnClipboard else {
            completion?(.refused, nil)
            return
        }
        guard isStillAllowed() else {
            completion?(.refused, nil)
            return
        }
        let pb = NSPasteboard.general
        let shouldKeepOnClipboard = keepOnClipboard
            && (preserveClipboardIfUnchangedSince == nil
                || pb.changeCount == preserveClipboardIfUnchangedSince)
        if let target {
            let activationPolicy = quickSendTarget?.activateIfLokiFrontmost ?? activateIfLokiFrontmost
            if let decision = Self.voiceTargetActivationPolicy(
                capturedPID: target.processIdentifier,
                frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                lokiPID: ProcessInfo.processInfo.processIdentifier,
                activateIfLokiFrontmost: activationPolicy
            ) {
                if decision == .refuse {
                    if shouldKeepOnClipboard {
                        let copied = copyTextToClipboard(text,
                                                         onlyIfChangeCount: preserveClipboardIfUnchangedSince)
                        completion?(copied ? .copiedToClipboard : .refused, nil)
                    } else {
                        completion?(.refused, nil)
                    }
                    return
                }
                if decision == .activateCapturedTarget { target.activate() }
            } else if !target.isActive {
                target.activate()
            }
        }

        willBorrowPasteboard?()
        if pendingPasteboardSnapshot == nil || pb.changeCount != lastOwnPasteboardChangeCount {
            pendingPasteboardSnapshot = Self.snapshotPasteboard(pb)
        }
        pasteboardRestoreWorkItem?.cancel()

        pb.clearContents()
        pb.setString(text, forType: .string)
        let changeCount = pb.changeCount
        lastOwnPasteboardChangeCount = changeCount

        // Short delay to let target app accept focus
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.focusSettleDelay) { [weak self] in
            guard let self else {
                completion?(.refused, nil)
                return
            }
            guard self.lastOwnPasteboardChangeCount == changeCount else {
                completion?(.refused, nil)
                return
            }
            guard isStillAllowed() else {
                if self.lastOwnPasteboardChangeCount == changeCount {
                    self.schedulePasteboardRestore(after: 0)
                }
                completion?(Self.pasteStageOutcome(canPost: false, keepOnClipboard: shouldKeepOnClipboard,
                                                   clipboardStillHasText: pb.changeCount == changeCount
                                                        && pb.string(forType: .string) == text,
                                                   isStillAllowed: false), nil)
                return
            }
            let posted = target.map { targetApp in
                self.sendPaste(to: targetApp, changeCount: changeCount) {
                    guard isStillAllowed() else { return false }
                    if let quickSendTarget, !self.quickSendTargetIsCurrentBeforePaste(quickSendTarget) {
                        return false
                    }
                    return self.lastOwnPasteboardChangeCount == changeCount && pb.changeCount == changeCount
                }
            } ?? false
            // Waiting for physical modifiers can let another paste stage its clipboard.
            guard self.lastOwnPasteboardChangeCount == changeCount else {
                completion?(.refused, nil)
                return
            }
            if !posted && !isStillAllowed() {
                self.schedulePasteboardRestore(after: 0)
                completion?(Self.pasteStageOutcome(canPost: false, keepOnClipboard: shouldKeepOnClipboard,
                                                   clipboardStillHasText: pb.changeCount == changeCount
                                                        && pb.string(forType: .string) == text,
                                                   isStillAllowed: false), nil)
                return
            }
            let clipboardStillHasText = pb.changeCount == changeCount && pb.string(forType: .string) == text
            if shouldKeepOnClipboard {
                self.pendingPasteboardSnapshot = nil
                self.lastOwnPasteboardChangeCount = -1
            } else {
                self.schedulePasteboardRestore(after: posted ? Self.blindPasteRestoreDelay : 0)
            }
            if posted, let quickSendTarget {
                Task { @MainActor [weak self] in
                    guard let self else {
                        completion?(.posted, nil)
                        return
                    }
                    let receipt = await self.confirmQuickSendPaste(quickSendTarget)
                    completion?(.posted, receipt)
                }
            } else {
                let outcome = Self.pasteStageOutcome(canPost: posted, keepOnClipboard: shouldKeepOnClipboard,
                                                     clipboardStillHasText: clipboardStillHasText)
                completion?(outcome, nil)
            }
        }
    }

    static func pasteStageOutcome(canPost: Bool, keepOnClipboard: Bool,
                                  clipboardStillHasText: Bool,
                                  isStillAllowed: Bool = true) -> ClipboardPasteOutcome {
        guard isStillAllowed else { return .refused }
        if canPost { return .posted }
        if keepOnClipboard && clipboardStillHasText { return .copiedToClipboard }
        return .refused
    }

    func captureVoiceReleaseTarget() -> VoiceReleaseTarget? {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        guard let frontmost = NSWorkspace.shared.frontmostApplication else { return nil }
        let lokiIsFrontmost = frontmost.processIdentifier == ownPID
        let app: NSRunningApplication?
        if lokiIsFrontmost {
            // Preserve Start/Stop from Loki by capturing the last outside app,
            // but never treat it as active if another app is actually frontmost.
            app = resolveTargetApp()
        } else if frontmost.activationPolicy == .regular {
            app = frontmost
        } else {
            app = nil
        }
        guard let app, app.processIdentifier != ownPID else { return nil }

        var capturedElement: AXUIElement?
        var sourceValue: String?
        var selection: CFRange?
        if let element = focusedEditableElement(in: app),
           let value = stringValue(of: element) {
            var rangeObject: AnyObject?
            var range = CFRange(location: 0, length: 0)
            if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeObject) == .success,
               let axRange = Self.axValue(from: rangeObject), AXValueGetValue(axRange, .cfRange, &range),
               range.location >= 0, range.length >= 0,
               range.location <= (value as NSString).length,
               range.length <= (value as NSString).length - range.location {
                capturedElement = element
                sourceValue = value
                selection = range
            }
        }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == frontmost.processIdentifier else { return nil }
        return VoiceReleaseTarget(processIdentifier: app.processIdentifier, application: app,
                                  applicationName: app.localizedName,
                                  element: capturedElement, sourceValue: sourceValue, selection: selection,
                                  activateIfLokiFrontmost: lokiIsFrontmost)
    }

    func captureVoiceReleaseSnapshot() -> VoiceReleaseSnapshot {
        let pasteboardChangeCount = NSPasteboard.general.changeCount
        return VoiceReleaseSnapshot(target: captureVoiceReleaseTarget(),
                                     pasteboardChangeCount: pasteboardChangeCount)
    }

    func verifiedVoicePasteTarget(from releaseTarget: VoiceReleaseTarget, text: String) -> QuickSendPasteTarget? {
        guard let element = releaseTarget.element,
              let sourceValue = releaseTarget.sourceValue,
              let selection = releaseTarget.selection,
              let expected = Self.quickSendExpectedValue(before: sourceValue, range: selection,
                                                         insertedText: text) else { return nil }
        return QuickSendPasteTarget(processIdentifier: releaseTarget.processIdentifier,
                                    application: releaseTarget.application, element: element,
                                    sourceValue: sourceValue,
                                    selection: selection, expectedValue: expected,
                                    activateIfLokiFrontmost: releaseTarget.activateIfLokiFrontmost)
    }

    nonisolated static func voiceTargetActivation(capturedPID: pid_t, frontmostPID: pid_t?,
                                                   lokiPID: pid_t, activateIfLokiFrontmost: Bool) -> VoiceTargetActivation {
        if frontmostPID == capturedPID { return .keepCurrentFocus }
        if activateIfLokiFrontmost && frontmostPID == lokiPID { return .activateCapturedTarget }
        return .refuse
    }

    nonisolated static func voiceTargetActivationPolicy(capturedPID: pid_t, frontmostPID: pid_t?,
                                                         lokiPID: pid_t,
                                                         activateIfLokiFrontmost: Bool?) -> VoiceTargetActivation? {
        guard let activateIfLokiFrontmost else { return nil }
        return voiceTargetActivation(capturedPID: capturedPID, frontmostPID: frontmostPID,
                                     lokiPID: lokiPID, activateIfLokiFrontmost: activateIfLokiFrontmost)
    }

    @discardableResult
    public func copyTextToClipboard(_ text: String, onlyIfChangeCount expectedChangeCount: Int? = nil) -> Bool {
        guard !text.isEmpty else { return false }
        let pasteboard = NSPasteboard.general
        guard expectedChangeCount == nil || pasteboard.changeCount == expectedChangeCount else { return false }
        willBorrowPasteboard?()
        guard expectedChangeCount == nil || pasteboard.changeCount == expectedChangeCount else { return false }
        pasteboardRestoreWorkItem?.cancel()
        pasteboardRestoreWorkItem = nil
        pendingPasteboardSnapshot = nil
        lastOwnPasteboardChangeCount = -1
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    func postQuickSendReturn(for receipt: QuickSendPasteReceipt,
                             isStillAllowed: @escaping @MainActor () -> Bool) -> Bool {
        simulateKeyEvent(keyCode: 36, flags: []) { [weak self] in
            guard let self, self.quickSendTargetStillMatches(receipt.target) else { return false }
            return isStillAllowed()
        }
    }

    static func quickSendExpectedValue(before: String, range: CFRange, insertedText: String) -> String? {
        let ns = before as NSString
        guard range.location >= 0, range.length >= 0,
              range.location <= ns.length,
              range.length <= ns.length - range.location else { return nil }
        let expected = ns.replacingCharacters(in: NSRange(location: range.location, length: range.length),
                                              with: insertedText)
        return expected == before ? nil : expected
    }

    static func quickSendReturnIsAllowed(targetPID: pid_t, frontmostPID: pid_t?, sameField: Bool,
                                         expectedValue: String, actualValue: String?) -> Bool {
        targetPID == frontmostPID && sameField && actualValue == expectedValue
    }

    private func confirmQuickSendPaste(_ target: QuickSendPasteTarget) async -> QuickSendPasteReceipt? {
        // Rich/editable web fields may publish AX values shortly after paste.
        // Only this opt-in path pays for a few bounded read-back attempts.
        for attempt in 0..<3 {
            if quickSendTargetStillMatches(target) {
                return QuickSendPasteReceipt(target: target)
            }
            if attempt < 2 {
                try? await Task.sleep(for: .milliseconds(45))
            }
        }
        return nil
    }

    private func quickSendTargetStillMatches(_ target: QuickSendPasteTarget) -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier == target.processIdentifier,
              let focused = focusedEditableElement(in: app),
              CFEqual(focused, target.element),
              let actualValue = stringValue(of: target.element) else { return false }
        let foregroundPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        return Self.quickSendReturnIsAllowed(targetPID: target.processIdentifier,
                                             frontmostPID: foregroundPID,
                                             sameField: true,
                                             expectedValue: target.expectedValue,
                                             actualValue: actualValue)
    }

    private func quickSendTargetIsCurrentBeforePaste(_ target: QuickSendPasteTarget) -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier == target.processIdentifier, app.isActive,
              let focused = focusedEditableElement(in: app),
              stringValue(of: target.element) == target.sourceValue else { return false }
        var focusedPID: pid_t = 0
        guard AXUIElementGetPid(focused, &focusedPID) == .success else { return false }
        let selectionMatches = exactSelection(target.selection, in: target.element, fullText: target.sourceValue)
        let sourceMatches = stringValue(of: target.element) == target.sourceValue
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let currentChangeCount = NSPasteboard.general.changeCount
        return Self.canPostQuickSendPaste(targetPID: target.processIdentifier, frontmostPID: frontmostPID,
                                          focusedPID: focusedPID, sameElement: CFEqual(focused, target.element),
                                          sourceMatches: sourceMatches, selectionMatches: selectionMatches,
                                          stagedChangeCount: lastOwnPasteboardChangeCount,
                                          currentChangeCount: currentChangeCount)
            && NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier
            && app.isActive
    }

    /// ⌘V into the app in front with whatever is on the clipboard now
    /// (clipboard history writes its item first and leaves it there).
    /// `completion`: whether ⌘V was sent (false: the item is only on the clipboard).
    public func pasteCurrentClipboard(into targetPID: pid_t? = nil,
                                      completion: (@MainActor (Bool) -> Void)? = nil) {
        guard let target = resolvePasteTarget(targetPID) else { completion?(false); return }
        let changeCount = NSPasteboard.general.changeCount
        if !target.isActive { target.activate() }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.focusSettleDelay) { [weak self] in
            completion?(self?.sendPaste(to: target, changeCount: changeCount) ?? false)
        }
    }

    private func resolvePasteTarget(_ pid: pid_t?) -> NSRunningApplication? {
        guard let pid else { return resolveTargetApp() }
        return NSRunningApplication(processIdentifier: pid)
    }

    private func sendPaste(to target: NSRunningApplication, changeCount: Int,
                           shouldPost: @escaping @MainActor () -> Bool = { true }) -> Bool {
        simulateKeyEvent(keyCode: KeyboardLayout.keyCode(for: "v", ansi: 9), flags: .maskCommand) {
            guard !target.isTerminated && Self.canPostPaste(
                targetPID: target.processIdentifier,
                frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                stagedChangeCount: changeCount,
                currentChangeCount: NSPasteboard.general.changeCount
            ), shouldPost() else { return false }
            return !target.isTerminated && Self.canPostPaste(
                targetPID: target.processIdentifier,
                frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                stagedChangeCount: changeCount,
                currentChangeCount: NSPasteboard.general.changeCount
            )
        }
    }

    static func canPostPaste(targetPID: pid_t, frontmostPID: pid_t?, stagedChangeCount: Int, currentChangeCount: Int) -> Bool {
        targetPID == frontmostPID && stagedChangeCount == currentChangeCount
    }

    static func canPostReplacementPaste(targetPID: pid_t, frontmostPID: pid_t?, focusedPID: pid_t?,
                                        sameElement: Bool, sourceMatches: Bool, selectionMatches: Bool,
                                        stagedChangeCount: Int, currentChangeCount: Int) -> Bool {
        targetPID == frontmostPID && targetPID == focusedPID && sameElement && sourceMatches && selectionMatches
            && stagedChangeCount == currentChangeCount
    }

    static func canPostQuickSendPaste(targetPID: pid_t, frontmostPID: pid_t?, focusedPID: pid_t?,
                                      sameElement: Bool, sourceMatches: Bool, selectionMatches: Bool,
                                      stagedChangeCount: Int, currentChangeCount: Int) -> Bool {
        canPostReplacementPaste(targetPID: targetPID, frontmostPID: frontmostPID, focusedPID: focusedPID,
                                sameElement: sameElement, sourceMatches: sourceMatches,
                                selectionMatches: selectionMatches, stagedChangeCount: stagedChangeCount,
                                currentChangeCount: currentChangeCount)
    }

    static func sourceMatchesCapturedValue(expected: String?, current: String) -> Bool {
        expected == nil || expected == current
    }

    @discardableResult
    internal func simulateKeyEvent(keyCode: CGKeyCode, flags: CGEventFlags, targetPID: pid_t? = nil,
                                   shouldPost: @MainActor () -> Bool = { true }) -> Bool {
        // Wait briefly (up to 60ms) if the user is still releasing Option/Shift/Control
        // from a hotkey (e.g. ⌥Space, ⌥\, ⌘⇧G) so physical modifiers never turn
        // synthetic ⌘V into ⌘⌥V or literal "v".
        let unwantedModifiers: CGEventFlags = [.maskAlternate, .maskShift, .maskControl]
        let releaseDeadline = Date().addingTimeInterval(0.06)
        while Date() < releaseDeadline {
            let physical = CGEventSource.flagsState(.combinedSessionState)
            if physical.intersection(unwantedModifiers).isEmpty {
                break
            }
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.005))
        }

        // macOS drops a synthetic key without an error when it cannot match this
        // process to its permission (Loki.app replaced on disk while open, or the
        // permission removed). A dropped ⌘V must not count as a paste: say so,
        // and let the caller use its fallback instead of reporting success.
        guard CGPreflightPostEventAccess() else {
            Logger(subsystem: "com.uday.loki", category: "writing")
                .error("key not sent: macOS denies event posting to this Loki process")
            if !MLXServerController.isRunningUnderTests {
                FeedbackPill.shared.show("Can’t type into apps · quit and reopen Loki",
                                         symbol: "exclamationmark", tint: UI.writingAccent)
            }
            return false
        }
        guard shouldPost() else { return false }
        let src = CGEventSource(stateID: .privateState)
        let cleanFlags = flags.subtracting(unwantedModifiers)
        guard let down = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: false) else { return false }
        down.flags = cleanFlags
        up.flags = cleanFlags
        if let targetPID {
            down.postToPid(targetPID)
            up.postToPid(targetPID)
        } else {
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
        return true
    }
}
