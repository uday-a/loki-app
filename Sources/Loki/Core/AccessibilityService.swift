@preconcurrency import ApplicationServices
import AppKit
import Foundation
import os

public struct CaretInfo: @unchecked Sendable {
    public let element: AXUIElement?
    public let text: String
    public let range: CFRange
    public let screenRect: CGRect
    public let isSelection: Bool
    var writingDraft: (any WritingDraft)? = nil
    var unsupportedWritingContent = false
}

public struct FocusedFieldInfo: @unchecked Sendable {
    public let element: AXUIElement
    public let fullText: String
    /// Start of the editable prose in the host’s UTF-16 coordinates.
    let textOffset: Int
    public let caretRange: CFRange
    public let elementRect: CGRect
    /// On-screen caret bounds (AppKit coordinates), when the element
    /// reports them; used by the next-to-cursor icon anchor.
    public let caretRect: CGRect?
}

struct QuickSendPasteTarget: @unchecked Sendable {
    let processIdentifier: pid_t
    let application: NSRunningApplication?
    let element: AXUIElement
    let sourceValue: String
    let selection: CFRange
    let expectedValue: String
    let activateIfLokiFrontmost: Bool
}

struct VoiceReleaseTarget: @unchecked Sendable {
    let processIdentifier: pid_t
    let application: NSRunningApplication
    let applicationName: String?
    let element: AXUIElement?
    let sourceValue: String?
    let selection: CFRange?
    let activateIfLokiFrontmost: Bool
}

struct VoiceReleaseSnapshot: @unchecked Sendable {
    let target: VoiceReleaseTarget?
    let pasteboardChangeCount: Int
}

enum VoiceTargetActivation: Equatable, Sendable {
    case keepCurrentFocus
    case activateCapturedTarget
    case refuse
}

struct QuickSendPasteReceipt: @unchecked Sendable {
    let target: QuickSendPasteTarget
}

public enum ClipboardPasteOutcome: Sendable, Equatable {
    case posted
    case copiedToClipboard
    case refused
}

@MainActor
public final class AccessibilityService {
    public static let shared = AccessibilityService()

    private enum VerifiedPasteResult: Equatable {
        case notPosted
        case declined
        case posted
    }

    private var lastTargetApp: NSRunningApplication?
    private var activatedAccessibilityPids: Set<pid_t> = []
    var unresponsiveUntil: [pid_t: Date] = [:]

    /// True while a frontmost app that returned `.cannotComplete` (hung/beachballing)
    /// is inside its 2 s backoff window so polling never freezes Loki's main thread.
    nonisolated static func isBackedOff(pid: pid_t, now: Date, table: [pid_t: Date]) -> Bool {
        guard let until = table[pid] else { return false }
        return until > now
    }

    /// Activates both `AXEnhancedUserInterface` (Chromium/Firefox) and
    /// `AXManualAccessibility` (Electron/Slack/Discord/Obsidian) once per PID,
    /// avoiding redundant IPC on every 350ms poll tick.
    private func ensureAccessibilityActivated(for pid: pid_t, appElement: AXUIElement) {
        guard !activatedAccessibilityPids.contains(pid) else { return }
        if activatedAccessibilityPids.count >= 128 {
            activatedAccessibilityPids.removeAll()
        }
        AXUIElementSetMessagingTimeout(appElement, 0.25)
        let e1 = AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        if e1 == .cannotComplete {
            unresponsiveUntil[pid] = Date().addingTimeInterval(2.0)
            return
        }
        let e2 = AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        if e2 == .cannotComplete {
            unresponsiveUntil[pid] = Date().addingTimeInterval(2.0)
            return
        }
        activatedAccessibilityPids.insert(pid)
    }

    public func resetAccessibilityActivationCache() {
        activatedAccessibilityPids.removeAll()
        unresponsiveUntil.removeAll()
    }

    private init() {
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier,
           front.activationPolicy == .regular {
            self.lastTargetApp = front
        }

        // Track the last non-Loki frontmost app
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
               app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
               app.activationPolicy == .regular {
                Task { @MainActor [weak self] in
                    self?.lastTargetApp = app
                }
            }
        }
    }

    /// Checks if accessibility trust is granted, prompting the user if not.
    public func checkAccessibilityPermissions(promptIfNeeded: Bool = true) -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: promptIfNeeded] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// Determines the active user application (editor, browser, etc.) to target.
    public func resolveTargetApp() -> NSRunningApplication? {
        let myPid = ProcessInfo.processInfo.processIdentifier

        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != myPid,
           front.activationPolicy == .regular {
            lastTargetApp = front
            return front
        }

        if let active = NSWorkspace.shared.runningApplications.first(where: {
            $0.activationPolicy == .regular && $0.isActive && $0.processIdentifier != myPid
        }) {
            lastTargetApp = active
            return active
        }

        return lastTargetApp
    }

    /// Captures the focused element, current text at caret/selection, and caret screen bounds.
    /// Never returns nil; if no selection/caret text is found, returns a CaretInfo with empty text so the UI opens reliably.
    /// What a rewrite covers when nothing is selected.
    public enum RewriteScope { case sentence, field }

    /// The text to rewrite: the selection if there is one; otherwise, with
    /// `.field` (Right ⌥ tap/double-tap, rephrase card), the whole field —
    /// or the paragraph at the caret for long fields — and with `.sentence`
    /// the sentence around the caret.
    public func getCaretContext(scope: RewriteScope = .field) -> CaretInfo {
        guard let app = resolveTargetApp() else {
            return fallbackCaretInfo()
        }

        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        ensureAccessibilityActivated(for: app.processIdentifier, appElement: appElement)
        var focusedElement: AXUIElement? = nil

        var focusedElementObj: AnyObject?
        let focusedErr = AXUIElementCopyAttributeValue(
            appElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedElementObj
        )

        if focusedErr == .success, let obj = Self.axUIElement(from: focusedElementObj) {
            focusedElement = obj
        } else {
            // Fallback: check main window's focused UI element
            var mainWinObj: AnyObject?
            if AXUIElementCopyAttributeValue(appElement, kAXMainWindowAttribute as CFString, &mainWinObj) == .success,
               let win = Self.axUIElement(from: mainWinObj) {
                var winElObj: AnyObject?
                if AXUIElementCopyAttributeValue(win, kAXFocusedUIElementAttribute as CFString, &winElObj) == .success {
                    focusedElement = Self.axUIElement(from: winElObj)
                }
            }
        }

        // 1. Check if there is active selected text via AX
        var selectedText: String? = nil
        var selectedRange = CFRange(location: 0, length: 0)
        let fullText = focusedElement.flatMap { stringValue(of: $0) }

        if let el = focusedElement {
            var rangeObj: AnyObject?
            if AXUIElementCopyAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, &rangeObj) == .success,
               let axVal = Self.axValue(from: rangeObj) {
                _ = AXValueGetValue(axVal, .cfRange, &selectedRange)
            }

            var textObj: AnyObject?
            if AXUIElementCopyAttributeValue(el, kAXSelectedTextAttribute as CFString, &textObj) == .success,
               let txt = textObj as? String, !txt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                selectedText = txt
            }

            // If selected range length > 0 but selectedText is nil, try parameterized attribute
            if selectedText == nil && selectedRange.length > 0 {
                var paramRange = selectedRange
                if let rangeVal = AXValueCreate(.cfRange, &paramRange) {
                    var strObj: AnyObject?
                    if AXUIElementCopyParameterizedAttributeValue(el, kAXStringForRangeParameterizedAttribute as CFString, rangeVal, &strObj) == .success,
                       let str = strObj as? String, !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        selectedText = str
                    }
                }
            }

            // Chromium/WebKit fallback: query AXSelectedTextMarkerRange when standard range/text is empty
            if selectedText == nil {
                var markerRangeObj: AnyObject?
                if AXUIElementCopyAttributeValue(el, "AXSelectedTextMarkerRange" as CFString, &markerRangeObj) == .success,
                   let mr = markerRangeObj {
                    var strObj: AnyObject?
                    if AXUIElementCopyParameterizedAttributeValue(el, "AXStringForTextMarkerRange" as CFString, mr as CFTypeRef, &strObj) == .success,
                       let str = strObj as? String, !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        selectedText = str
                    }
                }
            }
        }

        if let el = focusedElement, let fullText,
           isWritingPlaceholder(fullText, in: el, selection: selectedRange) {
            return CaretInfo(element: el, text: "", range: selectedRange,
                             screenRect: getBoundsForRange(element: el, range: selectedRange) ?? getDefaultCaretRect(),
                             isSelection: false)
        }

        if let resolved = Self.resolveSelection(in: fullText, reportedRange: selectedRange, reportedText: selectedText) {
            selectedText = resolved.text
            selectedRange = resolved.range
        }

        // 2. Query screen bounds
        let screenRect: CGRect
        if let el = focusedElement {
            screenRect = getBoundsForRange(element: el, range: selectedRange) ?? getDefaultCaretRect()
        } else {
            screenRect = getDefaultCaretRect()
        }

        let proseStart = if let fullText, let focusedElement { writingStart(in: fullText, element: focusedElement) } else { 0 }
        func writingTarget(_ text: String, range: CFRange, isSelection: Bool) -> CaretInfo {
            let target = Self.excludingPrefix(proseStart, from: text, range: range, fullText: fullText)
            return CaretInfo(element: focusedElement, text: target.text, range: target.range,
                             screenRect: screenRect, isSelection: isSelection && !target.text.isEmpty)
        }

        // 3. If selected text is available via AX, return immediately
        if let sel = selectedText {
            return writingTarget(sel, range: selectedRange, isSelection: true)
        }

        // 4. Caret only: the whole field, or for long fields the
        // paragraph at the caret (supersedes ISSUE-018's sentence-only rule);
        // `.sentence` keeps the sentence. Apply replaces exactly this range.
        // When the scope is empty (e.g. caret on a blank line in a long doc),
        // fall through to empty interactive mode instead of targeting fullText.
        if focusedElement != nil, let fullText,
           let target = Self.caretTarget(fullText: (fullText as NSString).substring(from: proseStart),
                                         location: max(0, selectedRange.location - proseStart), scope: scope) {
            return writingTarget(target.text, range: CFRange(location: proseStart + target.range.location,
                                                              length: target.range.length), isSelection: false)
        }

        // 5. Fallback: Try copying selection via clipboard simulation (works across browsers/Electron)
        // Only probe the clipboard when a real selection exists; never fire Cmd+C on a bare caret.
        if selectedRange.length > 0, let clipboardText = captureSelectedTextViaClipboard(), !clipboardText.isEmpty {
            let resolved = Self.resolveSelection(in: fullText, reportedRange: selectedRange, reportedText: clipboardText)
            return writingTarget(resolved?.text ?? clipboardText, range: resolved?.range ?? selectedRange, isSelection: true)
        }

        // 6. Default: return CaretInfo with empty text so the UI opens reliably
        return CaretInfo(
            element: focusedElement,
            text: "",
            range: proseStart == 0 ? selectedRange : CFRange(location: max(proseStart, selectedRange.location), length: 0),
            screenRect: screenRect,
            isSelection: false
        )
    }

    /// Pure caret-target resolver for step 4 of `getCaretContext`. Returns nil
    /// when the enclosing scope is blank (e.g. caret on a blank line after an
    /// unpunctuated heading in a long document) so we never fall back to the
    /// entire document.
    static func caretTarget(
        fullText: String,
        location: Int,
        scope: RewriteScope,
        cap: Int = fieldScopeCap
    ) -> (text: String, range: CFRange)? {
        guard !fullText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let (sentence, sentenceRange) = scope == .field
            ? fieldScope(in: fullText, at: location, cap: cap)
            : sentenceRange(in: fullText, at: location)
        guard !sentence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return (sentence, sentenceRange)
    }

    /// Side-effect-free selection query for polling: returns the current
    /// selection only when real text is selected. Never probes the clipboard
    /// and never falls back to the enclosing sentence.
    public func currentSelection() -> CaretInfo? {
        guard let app = resolveTargetApp(), let el = focusedEditableElement(in: app) else { return nil }
        return selection(in: el)
    }

    func selection(in el: AXUIElement) -> CaretInfo? {
        var selectedRange = CFRange(location: 0, length: 0)
        var rangeObj: AnyObject?
        if AXUIElementCopyAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, &rangeObj) == .success,
           let axVal = Self.axValue(from: rangeObj) {
            _ = AXValueGetValue(axVal, .cfRange, &selectedRange)
        }

        var selectedText = selectedRange.length > 0 ? selectedTextForVerification(in: el) : nil
        if selectedRange.length == 0 {
            var value: AnyObject?
            if AXUIElementCopyAttributeValue(el, kAXSelectedTextAttribute as CFString, &value) == .success,
               let text = value as? String, !text.isEmpty { selectedText = text }
        } else if selectedText == nil {
            var paramRange = selectedRange
            var value: AnyObject?
            if let param = AXValueCreate(.cfRange, &paramRange),
               AXUIElementCopyParameterizedAttributeValue(el, kAXStringForRangeParameterizedAttribute as CFString, param, &value) == .success {
                selectedText = value as? String
            }
        }
        guard selectedRange.length > 0 || selectedText != nil else { return nil }

        let fullText = stringValue(of: el)
        if let fullText, isWritingPlaceholder(fullText, in: el, selection: selectedRange) { return nil }
        guard let resolved = Self.resolveSelection(in: fullText, reportedRange: selectedRange, reportedText: selectedText) else {
            return nil
        }

        let screenRect = getBoundsForRange(element: el, range: resolved.range) ?? getDefaultCaretRect()
        let start = fullText.map { writingStart(in: $0, element: el) } ?? 0
        let target = Self.excludingPrefix(start, from: resolved.text, range: resolved.range, fullText: fullText)
        guard !target.text.isEmpty else { return nil }
        return CaretInfo(element: el, text: target.text, range: target.range, screenRect: screenRect, isSelection: true)
    }

    /// Resolves the focused UI element of an application element.
    /// Where the caret is, for placing a popup near it, without reading any
    /// text or touching the clipboard (getCaretContext can fire ⌘C). nil when
    /// the app in front doesn't expose its caret.
    public func caretScreenRect() -> CGRect? {
        guard let app = resolveTargetApp() else { return nil }
        let pid = app.processIdentifier
        guard !Self.isBackedOff(pid: pid, now: Date(), table: unresponsiveUntil) else { return nil }
        let appElement = AXUIElementCreateApplication(pid)
        guard let element = focusedElement(of: appElement, pid: pid) else { return nil }
        var range = CFRange(location: 0, length: 0)
        var rangeObj: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeObj) == .success,
              let value = Self.axValue(from: rangeObj), AXValueGetValue(value, .cfRange, &range) else { return nil }
        return getBoundsForRange(element: element, range: range)
    }

    func focusedElement(of appElement: AXUIElement, pid: pid_t? = nil) -> AXUIElement? {
        AXUIElementSetMessagingTimeout(appElement, 0.25)
        var focusedElementObj: AnyObject?
        let err = AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedElementObj)
        if err == .success, let el = Self.axUIElement(from: focusedElementObj) {
            return el
        }
        if err == .cannotComplete {
            if let pid { unresponsiveUntil[pid] = Date().addingTimeInterval(2.0) }
            return nil
        }
        var mainWinObj: AnyObject?
        if AXUIElementCopyAttributeValue(appElement, kAXMainWindowAttribute as CFString, &mainWinObj) == .success,
           let win = Self.axUIElement(from: mainWinObj) {
            var winElObj: AnyObject?
            if AXUIElementCopyAttributeValue(win, kAXFocusedUIElementAttribute as CFString, &winElObj) == .success {
                return Self.axUIElement(from: winElObj)
            }
        }
        return nil
    }

    /// Password fields must never be read, checked, or decorated.
    static func isSecureField(_ el: AXUIElement) -> Bool {
        var subroleObj: AnyObject?
        guard AXUIElementCopyAttributeValue(el, kAXSubroleAttribute as CFString, &subroleObj) == .success,
              let subrole = subroleObj as? String else { return false }
        return subrole == (kAXSecureTextFieldSubrole as String)
    }

    /// Pure classification for editable elements. Rejects read-only `AXTextArea`s
    /// (Terminal, Console, `<textarea readonly>`) where settable queries succeed
    /// and report `false` with no `AXEditableAncestor`.
    nonisolated static func isEditable(
        role: String?,
        isSecure: Bool,
        valueSettable: Bool?,
        selectedTextSettable: Bool?,
        hasEditableAncestor: Bool
    ) -> Bool {
        if isSecure { return false }
        if valueSettable == true || selectedTextSettable == true { return true }
        if hasEditableAncestor { return true }
        if valueSettable == nil && selectedTextSettable == nil {
            let textRoles: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole]
            if let role, textRoles.contains(role) { return true }
        }
        return false
    }

    /// True only when `el` is an editable text input (or sits inside a
    /// `contenteditable` ancestor), so passive selection/field polling never
    /// triggers on read-only webpage, terminal, or chat message text.
    static func isEditableElement(_ el: AXUIElement) -> Bool {
        let secure = isSecureField(el)
        if secure { return false }
        var roleObj: AnyObject?
        let role = (AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &roleObj) == .success)
            ? (roleObj as? String) : nil
        var valSet: DarwinBoolean = false
        let valErr = AXUIElementIsAttributeSettable(el, kAXValueAttribute as CFString, &valSet)
        let valueSettable: Bool? = (valErr == .success) ? valSet.boolValue : nil
        var selSet: DarwinBoolean = false
        let selErr = AXUIElementIsAttributeSettable(el, kAXSelectedTextAttribute as CFString, &selSet)
        let selectedTextSettable: Bool? = (selErr == .success) ? selSet.boolValue : nil
        var ancestorObj: AnyObject?
        let hasAncestor = (AXUIElementCopyAttributeValue(el, "AXEditableAncestor" as CFString, &ancestorObj) == .success)
            && (axUIElement(from: ancestorObj) != nil)
        return isEditable(
            role: role,
            isSecure: false,
            valueSettable: valueSettable,
            selectedTextSettable: selectedTextSettable,
            hasEditableAncestor: hasAncestor
        )
    }

    /// Context for Grammarly-style field mode: the focused editable element,
    /// its full text, caret range, and on-screen frame (AppKit coordinates).
    public func currentFocusedField() -> FocusedFieldInfo? {
        guard let app = resolveTargetApp(), let el = focusedEditableElement(in: app) else { return nil }
        return fieldInfo(for: el)
    }

    func focusedEditableElement(in app: NSRunningApplication) -> AXUIElement? {
        let pid = app.processIdentifier
        guard !Self.isBackedOff(pid: pid, now: Date(), table: unresponsiveUntil) else { return nil }
        let appElement = AXUIElementCreateApplication(pid)
        ensureAccessibilityActivated(for: pid, appElement: appElement)
        guard !Self.isBackedOff(pid: pid, now: Date(), table: unresponsiveUntil) else { return nil }
        guard let el = focusedElement(of: appElement, pid: pid), Self.isEditableElement(el) else { return nil }
        return el
    }

    func fieldInfo(for el: AXUIElement) -> FocusedFieldInfo? {
        guard let value = stringValue(of: el) else { return nil }

        var caretRange = CFRange(location: 0, length: 0)
        var rangeObj: AnyObject?
        if AXUIElementCopyAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, &rangeObj) == .success,
           let axVal = Self.axValue(from: rangeObj) {
            _ = AXValueGetValue(axVal, .cfRange, &caretRange)
        }
        let fullText = isWritingPlaceholder(value, in: el, selection: caretRange) ? "" : value
        if caretRange.length == 0 && !fullText.isEmpty {
            caretRange.location = adjustedCaretLocation(in: fullText, reportedLocation: caretRange.location, element: el)
        }

        var origin = CGPoint.zero
        var posObj: AnyObject?
        if AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posObj) == .success,
           let posVal = Self.axValue(from: posObj) {
            _ = AXValueGetValue(posVal, .cgPoint, &origin)
        }
        var size = CGSize.zero
        var sizeObj: AnyObject?
        if AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeObj) == .success,
           let sizeVal = Self.axValue(from: sizeObj) {
            _ = AXValueGetValue(sizeVal, .cgSize, &size)
        }
        guard size.width > 40 && size.height > 12 else { return nil }

        // The icon anchors to the box you see, not the whole text element: in
        // Notes, TextEdit, Mail or a long textarea the element is as tall as the
        // document and its "bottom-right" is off-screen (then clamped to an
        // unrelated spot). Clip to the nearest scroll view and the window.
        let visible = Self.visibleFieldRect(element: CGRect(origin: origin, size: size),
                                            scrollArea: frame(ofNearestScrollAreaAbove: el),
                                            window: frame(ofWindowOf: el))
        let elementRect = Self.flippedRect(
            visible,
            primaryHeight: NSScreen.screens.first?.frame.height ?? 0
        )
        let caretRect = getBoundsForRange(element: el, range: caretRange)

        let start = writingStart(in: fullText, element: el)
        return FocusedFieldInfo(element: el, fullText: (fullText as NSString).substring(from: start), textOffset: start,
                                caretRange: caretRange, elementRect: elementRect, caretRect: caretRect)
    }

    private static let timestampPrefix = try! NSRegularExpression(
        pattern: #"^([0-9]+(?:\.[0-9]+)?s|[0-9]{1,2}:[0-9]{2}(?::[0-9]{2})?)(?=[\s\u200B]|$)[\s\u200B]*"#
    )

    /// Some rich comment editors flatten an embedded timecode into AXValue.
    /// Require an attachment, link, or separate leading child containing just
    /// the timecode. A duration typed as part of ordinary prose stays editable.
    func writingStart(in value: String, element: AXUIElement) -> Int {
        guard let first = value.utf8.first, (48...57).contains(first),
              let prefix = Self.timestampPrefix.firstMatch(in: value, range: NSRange(value.startIndex..., in: value))
        else { return 0 }
        let token = (value as NSString).substring(with: prefix.range(at: 1))
        // Include the next character so a link covering the entire sentence
        // cannot be mistaken for a separate timestamp link.
        var range = CFRange(location: 0, length: min((value as NSString).length, NSMaxRange(prefix.range) + 1))
        var object: AnyObject?
        if let param = AXValueCreate(.cfRange, &range),
           AXUIElementCopyParameterizedAttributeValue(element, kAXAttributedStringForRangeParameterizedAttribute as CFString,
                                                       param, &object) == .success,
           let rich = object as? NSAttributedString, rich.length > 0 {
            for key in [kAXAttachmentTextAttribute, kAXLinkTextAttribute] {
                var span = NSRange()
                if rich.attribute(.init(key.takeUnretainedValue() as String), at: 0, effectiveRange: &span) != nil,
                   NSMaxRange(span) <= NSMaxRange(prefix.range) { return NSMaxRange(prefix.range) }
            }
        }
        // Chromium may expose the chip as a static-text leaf inside a group.
        var node = element
        for _ in 0..<5 {
            var children: CFArray?
            guard AXUIElementCopyAttributeValues(node, kAXChildrenAttribute as CFString, 0, 1, &children) == .success,
                  let child = (children as? [AXUIElement])?.first else { break }
            node = child
            let names = [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute]
            var values: CFArray?
            if NSMaxRange(prefix.range) < (value as NSString).length,
               AXUIElementCopyMultipleAttributeValues(child, names as CFArray, [], &values) == .success,
               let labels = values as? [Any],
               labels.compactMap({ $0 as? String }).contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines) == token }) {
                return NSMaxRange(prefix.range)
            }
        }
        return 0
    }

    private static func excludingPrefix(_ start: Int, from text: String, range: CFRange, fullText: String?)
        -> (text: String, range: CFRange) {
        guard start > 0, range.location < start, let source = fullText as NSString? else { return (text, range) }
        let end = min(range.location + range.length, source.length)
        guard end > start, range.location >= 0,
              source.substring(with: NSRange(location: range.location, length: end - range.location)) == text else {
            return ("", CFRange(location: start, length: 0))
        }
        let body = NSRange(location: start, length: end - start)
        return (source.substring(with: body), CFRange(location: start, length: body.length))
    }

    /// Use editor metadata, not the app alone: an IDE also contains chat,
    /// search and commit-message fields where people write prose.
    func isCodeEditor(in element: AXUIElement, app: NSRunningApplication) -> Bool {
        guard let bundleID = app.bundleIdentifier else { return false }
        let category = AppFilterStore.shared.apps.first(where: { $0.id == bundleID })?.category
            ?? AppFilterStore.categorize(bundleId: bundleID, name: app.localizedName ?? "", lsCategory: nil, path: "")
        guard category == .developer || category == .browsers else { return false }

        // Read the optional attributes together so editor detection does not
        // add a separate cross-process call for each one on every poll.
        let names = [kAXRoleAttribute, kAXIdentifierAttribute, "AXDOMIdentifier",
                     kAXDescriptionAttribute, kAXTitleAttribute, "AXDOMClassList"]
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &values) == .success,
              let fields = values as? [Any], fields.count == names.count else { return false }
        return Self.isCodeEditorField(
            role: fields[0] as? String,
            identifier: fields[1] as? String ?? fields[2] as? String,
            description: fields[3] as? String,
            title: fields[4] as? String,
            classes: fields[5] as? [String] ?? [],
            inDeveloperApp: category == .developer
        )
    }

    static func isCodeEditorField(role: String?, identifier: String?, description: String?, title: String? = nil,
                                  classes: [String] = [], inDeveloperApp: Bool = false) -> Bool {
        if role == "AXSourceEditor" || role == "AXCodeEditor" { return true }
        let id = identifier?.lowercased() ?? ""
        if ["sourceeditor", "source-editor", "codeeditor", "code-editor", "monaco-editor"].contains(id) { return true }
        let names = [description, title].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        if names.contains(where: { name in
            name == "source editor" || name == "code editor"
                || (name.hasPrefix("editor content;") && name.contains("accessibility options"))
                || (inDeveloperApp && (name == "editor content" || name.hasPrefix("editor for ")))
        }) { return true }
        return classes.contains { name in
            ["monaco-editor", "monaco-mouse-cursor-text", "ace_text-input"].contains(name)
                || (inDeveloperApp && name == "cm-content")
        }
    }

    func isBrowserAddressURL(in element: AXUIElement, app: NSRunningApplication) -> Bool {
        guard let bundleID = app.bundleIdentifier else { return false }
        let category = AppFilterStore.shared.apps.first(where: { $0.id == bundleID })?.category
            ?? AppFilterStore.categorize(bundleId: bundleID, name: app.localizedName ?? "", lsCategory: nil, path: "")
        guard category == .browsers, let value = stringValue(of: element), Self.isBrowserAddress(value) else {
            return false
        }

        func attribute(_ name: String, of node: AXUIElement) -> String? {
            var value: AnyObject?
            guard AXUIElementCopyAttributeValue(node, name as CFString, &value) == .success else { return nil }
            return value as? String
        }

        // A webpage can contain an ARIA toolbar and give an input any name.
        // Follow the parents to the browser window before trusting the field.
        var roles: [String] = []
        var node = element
        for _ in 0..<8 {
            var parentObject: AnyObject?
            guard AXUIElementCopyAttributeValue(node, kAXParentAttribute as CFString, &parentObject) == .success,
                  let parent = Self.axUIElement(from: parentObject),
                  let role = attribute(kAXRoleAttribute, of: parent) else { return false }
            if role == "AXWebArea" { return false }
            roles.append(role)
            if role == kAXWindowRole as String { break }
            node = parent
        }

        let usesChromiumToolbar = Self.chromiumToolbarBundlePrefixes.contains {
            bundleID == $0 || bundleID.hasPrefix($0 + ".")
        }
        return Self.isBrowserAddressField(
            ancestorRoles: roles,
            identifier: usesChromiumToolbar ? nil : attribute(kAXIdentifierAttribute, of: element)
                ?? attribute("AXDOMIdentifier", of: element),
            name: usesChromiumToolbar ? nil : attribute(kAXDescriptionAttribute, of: element)
                ?? attribute(kAXTitleAttribute, of: element),
            usesChromiumToolbar: usesChromiumToolbar
        )
    }

    private static let chromiumToolbarBundlePrefixes = [
        "com.google.Chrome", "org.chromium.Chromium", "com.brave.Browser", "com.microsoft.edgemac",
        "com.vivaldi.Vivaldi", "com.operasoftware.Opera"
    ]

    static func isBrowserAddressField(ancestorRoles: [String], identifier: String?, name: String?,
                                      usesChromiumToolbar: Bool) -> Bool {
        guard ancestorRoles.last == kAXWindowRole as String, !ancestorRoles.contains("AXWebArea") else { return false }
        if identifier == "WEB_BROWSER_ADDRESS_AND_SEARCH_FIELD" || identifier == "urlbar-input" { return true }
        guard ancestorRoles.contains(kAXToolbarRole as String) else { return false }
        return usesChromiumToolbar || ["Address and search bar", "Address and Search", "Address bar", "Search or enter address"].contains(name ?? "")
    }

    static func isBrowserAddress(_ text: String) -> Bool {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains(where: \.isWhitespace) else { return false }

        if let url = URLComponents(string: value), let scheme = url.scheme?.lowercased() {
            if value.dropFirst(scheme.count).hasPrefix("://") {
                return url.host?.isEmpty == false || (scheme == "file" && url.path.hasPrefix("/"))
            }
            if ["about", "blob", "data", "view-source"].contains(scheme) { return !url.path.isEmpty }
        }

        // Browsers often omit the scheme in the displayed URL.
        guard let url = URLComponents(string: "https://" + value),
              url.user == nil, url.password == nil, let host = url.host else { return false }
        if host.caseInsensitiveCompare("localhost") == .orderedSame || host.hasPrefix("[") { return true }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count > 1, labels.allSatisfy({ !$0.isEmpty }) else { return false }
        return labels.last?.first?.isLetter == true || (labels.count == 4 && labels.allSatisfy { UInt8($0) != nil })
    }

    /// Reconciles Chromium/Electron's `kAXSelectedTextRange` and `kAXSelectedText`
    /// with `kAXValue` (`fullText`). In Slack's Quill editor, multi-line `<p>`
    /// blocks are separated by `\n` in `kAXValue` while `kAXSelectedTextRange`
    /// and `kAXSelectedText` omit `\n` between `<p>` elements.
    internal static func resolveSelection(in fullText: String?, reportedRange: CFRange, reportedText: String?) -> (text: String, range: CFRange)? {
        guard let raw = reportedText, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        guard let fullText = fullText, !fullText.isEmpty else {
            let fallbackRange = reportedRange.length > 0
                ? reportedRange
                : CFRange(location: max(0, reportedRange.location), length: (raw as NSString).length)
            return (raw, fallbackRange)
        }

        let nsFull = fullText as NSString
        let fullLen = nsFull.length

        // 1. Direct match at reportedRange in fullText.
        if reportedRange.location >= 0,
           reportedRange.length > 0,
           reportedRange.location + reportedRange.length <= fullLen {
            let sub = nsFull.substring(with: NSRange(location: reportedRange.location, length: reportedRange.length))
            if sub == raw {
                return (sub, reportedRange)
            }
        }

        // 2. Exact substring match in fullText (e.g. Line 2+ shifted by preceding \n count).
        let rawLen = (raw as NSString).length
        if rawLen > 0 && rawLen <= fullLen {
            var bestRange: NSRange?
            var searchStart = 0
            while searchStart <= fullLen - rawLen {
                let found = nsFull.range(of: raw, options: [], range: NSRange(location: searchStart, length: fullLen - searchStart))
                guard found.location != NSNotFound else { break }
                if let currentBest = bestRange {
                    if abs(found.location - reportedRange.location) < abs(currentBest.location - reportedRange.location) {
                        bestRange = found
                    }
                } else {
                    bestRange = found
                }
                searchStart = found.location + 1
            }
            if let match = bestRange {
                return (raw, CFRange(location: match.location, length: match.length))
            }
        }

        // 3. Multi-paragraph selection where Chromium stripped \n from reportedText
        // and omitted \n from reportedRange.
        if reportedRange.location >= 0 && reportedRange.length > 0 {
            var nonNLCount = 0
            var realStart: Int?
            var realEnd: Int?
            for i in 0..<fullLen {
                let ch = nsFull.character(at: i)
                if nonNLCount == reportedRange.location && realStart == nil && ch != 10 {
                    realStart = i
                }
                if ch != 10 {
                    nonNLCount += 1
                }
                if nonNLCount == reportedRange.location + reportedRange.length && realEnd == nil {
                    realEnd = i + 1
                    break
                }
            }
            if let s = realStart, let e = realEnd, e >= s, e <= fullLen {
                let candidate = nsFull.substring(with: NSRange(location: s, length: e - s))
                let strippedCandidate = candidate.replacingOccurrences(of: "\n", with: "")
                let strippedRaw = raw.replacingOccurrences(of: "\n", with: "")
                if strippedCandidate == strippedRaw {
                    return (candidate, CFRange(location: s, length: e - s))
                }
            }
        }

        let fallbackLen = reportedRange.length > 0 ? reportedRange.length : rawLen
        return (raw, CFRange(location: max(0, reportedRange.location), length: fallbackLen))
    }

    /// Adjusts caret location when Chromium omits `<p>` newlines from `kAXSelectedTextRange`.
    private func adjustedCaretLocation(in fullText: String, reportedLocation: Int, element: AXUIElement) -> Int {
        let ns = fullText as NSString
        guard ns.length > 0 else { return 0 }
        var lineObj: AnyObject?
        if AXUIElementCopyAttributeValue(element, "AXInsertionPointLineNumber" as CFString, &lineObj) == .success,
           let lineNum = (lineObj as? NSNumber)?.intValue, lineNum > 0 {
            // Find the start of line `lineNum` (0-indexed) in fullText.
            var currentLine = 0
            var lineStart = 0
            for i in 0..<ns.length {
                if ns.character(at: i) == 10 {
                    currentLine += 1
                    if currentLine == lineNum {
                        lineStart = i + 1
                        break
                    }
                }
            }
            if reportedLocation < lineStart {
                return min(ns.length, reportedLocation + lineNum)
            }
        }
        return max(0, min(reportedLocation, ns.length))
    }

    private func fallbackCaretInfo() -> CaretInfo {
        return CaretInfo(
            element: nil,
            text: "",
            range: CFRange(location: 0, length: 0),
            screenRect: getDefaultCaretRect(),
            isSelection: false
        )
    }

    /// Replaces the target text at the caret or selection.
    ///
    /// Prefers a verified synthetic paste over a direct AX value set: a
    /// paste is a normal user edit, so the host app registers it in its
    /// undo stack (Cmd+Z restores the original text). A direct
    /// `kAXSelectedText` set bypasses the host's undo manager — in
    /// TextEdit it is not undoable at all and even discards the user's
    /// own typing history. The paste is verified by read-back; when it
    /// cannot be verified or clearly did not land, the AX set remains
    /// as the fallback.
    public var lastReplaceLog: [String] = []

    /// Verifies that `range` in `before` still holds `expected` (allowing for
    /// Chromium's stripped paragraph newlines), or relocates it to the nearest
    /// exact occurrence. Returns nil when the expected text was edited or deleted.
    static func verifiedTargetRange(before: String, range: CFRange, expected: String?) -> CFRange? {
        let nsBefore = before as NSString
        let clampedLoc = max(0, min(range.location, nsBefore.length))
        let clampedLen = max(0, min(range.length, nsBefore.length - clampedLoc))
        let clamped = CFRange(location: clampedLoc, length: clampedLen)
        guard let expected, !expected.isEmpty else { return clamped }
        let sub = nsBefore.substring(with: NSRange(location: clampedLoc, length: clampedLen))
        let normSub = sub.replacingOccurrences(of: "\n", with: "")
        let normExp = expected.replacingOccurrences(of: "\n", with: "")
        if sub == expected || (!normExp.isEmpty && normSub == normExp) {
            return clamped
        }
        if let relocated = resolveSelection(in: before, reportedRange: range, reportedText: expected),
           relocated.range.location >= 0,
           relocated.range.length > 0,
           relocated.range.location + relocated.range.length <= nsBefore.length {
            let relSub = nsBefore.substring(with: NSRange(location: relocated.range.location, length: relocated.range.length))
            if relSub == expected || (!normExp.isEmpty && relSub.replacingOccurrences(of: "\n", with: "") == normExp) {
                return relocated.range
            }
        }
        return nil
    }

    /// Clipboard paste is only available when no AX element was captured.
    nonisolated static func shouldPasteFallback(hasElement: Bool) -> Bool {
        !hasElement
    }

    static let slackBundleIdentifier = "com.tinyspeck.slackmacgap"

    func isPlainWritingTarget(_ caret: CaretInfo, probeSlack: Bool = true) -> Bool {
        if caret.unsupportedWritingContent { return false }
        if caret.writingDraft != nil { return true }
        guard case .prose = GenericTextParser().extract(caret.text, from: nil) else { return false }
        guard let element = caret.element, !caret.text.isEmpty else { return true }
        return isPlainWritingRange(in: element, range: caret.range, text: caret.text, probeSlack: probeSlack)
    }

    /// Only borrow Slack's clipboard for an explicit writing action, never
    /// while polling the caret. Restore its previous selection afterwards.
    func prepareWritingTarget(_ caret: CaretInfo) -> CaretInfo {
        guard caret.writingDraft == nil, let el = caret.element, caret.range.length > 0,
              let app = NSWorkspace.shared.frontmostApplication, WritingEditor(bundleIdentifier: app.bundleIdentifier) != .generic,
              let focused = focusedEditableElement(in: app), CFEqual(el, focused),
              let before = stringValue(of: el), let previous = selectedTextRange(of: el),
              let range = Self.verifiedTargetRange(before: before, range: caret.range, expected: caret.text),
              range.location == caret.range.location, range.length == caret.range.length else { return caret }
        let editor = WritingEditor(bundleIdentifier: app.bundleIdentifier)
        // If all chips precede a plain trailing run, replace just that run.
        // The actual Slack objects then never enter the replacement range.
        if editor == .slack, let prose = SlackTextParser.slackProseAfterLeadingMentions(caret.text) {
            let suffix = (caret.text as NSString).substring(with: prose)
            let tail = CFRange(location: range.location + prose.location, length: prose.length)
            if isPlainWritingRange(in: el, range: tail, text: suffix, probeSlack: true) {
                return CaretInfo(element: el, text: suffix, range: tail, screenRect: caret.screenRect, isSelection: caret.isSelection)
            }
        }
        let alreadySelected = exactSelection(range, in: el, fullText: before)
        defer {
            if !alreadySelected, replacementTargetIsCurrent(el, before: before, range: range) {
                _ = selectRangeInElement(previous, in: el, fullText: before)
            }
        }
        guard alreadySelected || selectRangeInElement(range, in: el, fullText: before),
              let copied = captureSelectionPasteboard(shouldCopy: { self.replacementTargetIsCurrent(el, before: before, range: range) }),
              replacementTargetIsCurrent(el, before: before, range: range) else { return caret }
        var target = caret
        switch editor.parser.extract(caret.text, from: copied) {
        case .structured(let draft):
            if copied.chromium != nil || isPlainWritingRange(in: el, range: range, text: caret.text, probeSlack: true) {
                target.writingDraft = draft
            } else {
                target.unsupportedWritingContent = true
            }
        case .prose(let span):
            guard span.location >= 0, span.length > 0, NSMaxRange(span) <= caret.text.utf16.count else {
                target.unsupportedWritingContent = true
                return target
            }
            if span.length != caret.text.utf16.count {
                return CaretInfo(element: el, text: (caret.text as NSString).substring(with: span),
                                 range: CFRange(location: range.location + span.location, length: span.length),
                                 screenRect: caret.screenRect, isSelection: caret.isSelection)
            }
        case .unsupported:
            target.unsupportedWritingContent = true
        }
        return target
    }

    private func isPlainWritingRange(in element: AXUIElement, range: CFRange, text: String, probeSlack: Bool,
                                     selectionCopy: WritingSelectionCopy? = nil) -> Bool {
        var pid: pid_t = 0
        let app = AXUIElementGetPid(element, &pid) == .success ? NSRunningApplication(processIdentifier: pid) : nil
        let editor = WritingEditor(bundleIdentifier: app?.bundleIdentifier)
        let isSlack = editor == .slack
        if editor != .generic, !probeSlack { return false }
        var decision = "formatted accessibility attributes"
        defer {
            if isSlack {
                Logger(subsystem: "com.uday.loki", category: "writing").debug(
                    "Slack plain-text check: \(decision, privacy: .public)"
                )
            }
        }
        var requested = range
        var object: AnyObject?
        var hasPlainWordAttributes = false
        if let param = AXValueCreate(.cfRange, &requested),
           AXUIElementCopyParameterizedAttributeValue(element, kAXAttributedStringForRangeParameterizedAttribute as CFString,
                                                       param, &object) == .success,
           let value = object as? NSAttributedString {
            if Self.hasRichText(value, monospaceIsRich: !isSlack) { return false }
            // A hidden toolbar cannot report a style. For a copied word, a concrete
            // font across the exact range also verifies ordinary, non-code text.
            if selectionCopy != nil, value.string == text, value.length > 0,
               !Self.hasRichText(value, monospaceIsRich: true) {
                hasPlainWordAttributes = true
                value.enumerateAttributes(in: NSRange(location: 0, length: value.length)) { attributes, _, stop in
                    if attributes[.font] == nil && attributes[.init("AXFont")] == nil {
                        hasPlainWordAttributes = false
                        stop.pointee = true
                    }
                }
            }
        }
        guard editor != .generic else { return true }
        decision = "target focus or range was unavailable"
        guard let app, app.isActive, let focused = focusedEditableElement(in: app), CFEqual(focused, element),
              let before = stringValue(of: element),
              let verified = Self.verifiedTargetRange(before: before, range: range, expected: text) else { return false }
        let alreadySelected = exactSelection(verified, in: element, fullText: before)
        let previous: CFRange?
        if alreadySelected {
            previous = nil
        } else {
            guard let selection = selectedTextRange(of: element) else { return false }
            previous = selection
        }
        decision = "clipboard copy or selection could not be verified"
        defer {
            if let previous, app.isActive, stringValue(of: element) == before,
               exactSelection(verified, in: element, fullText: before) {
                _ = selectRangeInElement(previous, in: element, fullText: before)
            }
        }
        guard alreadySelected || selectRangeInElement(verified, in: element, fullText: before),
              let copied = selectionCopy ?? captureSelectionPasteboard(shouldCopy: {
                  replacementTargetIsCurrent(element, before: before, range: verified)
              }), WritingSelectionCopy.matches(copied.text, selected: text),
              replacementTargetIsCurrent(element, before: before, range: verified) else { return false }
        if editor == .teams {
            guard case .prose(let span) = editor.parser.extract(text, from: copied) else { return false }
            return span == NSRange(text.startIndex..., in: text)
        }
        var verifiedRTF = false
        if let data = copied.chromium {
            // Never flatten an embed or a style through the plain fallback.
            guard let json = SlackRichDraft.deltaJSON(in: data),
                  let doc = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
                  let ops = doc["ops"] as? [[String: Any]], !ops.isEmpty,
                  ops.allSatisfy({ $0["insert"] is String && $0.keys.allSatisfy { $0 == "insert" } }),
                  WritingSelectionCopy.matches(ops.compactMap { $0["insert"] as? String }.joined(), selected: text)
            else { return false }
            return true
        }
        if let rtf = copied.rtf {
            decision = "RTF contained formatting or did not match the selection"
            guard let formatted = try? NSAttributedString(
                data: rtf, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil
            ), WritingSelectionCopy.matches(formatted.string, selected: text),
               !Self.hasRichText(formatted, monospaceIsRich: true) else { return false }
            verifiedRTF = true
        }
        // Slack's plain text projection can omit mention and formatting metadata.
        if let html = copied.html, !html.isEmpty {
            let formatted = SlackTextParser.hasRichComposerHTML(html)
            decision = formatted ? "HTML contained a formatted element" : "plain HTML verified"
            return !formatted
        }
        if verifiedRTF {
            decision = "plain RTF verified"
            return true
        }
        // Slack can copy only a string. Confirm that the composer exposes one
        // ordinary text run and that its formatting controls are off.
        let selection = NSRange(location: verified.location, length: verified.length)
        let plainRun = hasPlainSlackRun(in: element, value: before, containing: selection)
        let plainFormatting = plainRun && (plainSlackFormatting(near: element) ?? hasPlainWordAttributes)
        guard plainFormatting, replacementTargetIsCurrent(element, before: before, range: verified) else {
            decision = plainRun ? "formatting toolbar did not verify plain text" : "composer did not expose one plain text run"
            return false
        }
        decision = "plain Slack composer verified"
        return true
    }

    private static let slackFormattingControls: Set<String> = [
        "Bold", "Italic", "Underline", "Strikethrough", "Link", "Ordered list", "Bulleted list", "Blockquote", "Code", "Code block"
    ]

    static func slackFormattingIsOff(_ controls: [String: Int]) -> Bool {
        slackFormattingControls.allSatisfy { controls[$0] == 0 } && controls["Divider", default: 0] == 0
    }

    func slackAXValue(_ attribute: String, in element: AXUIElement) -> AnyObject? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    /// Only count an ordinary accessibility leaf when its location in the
    /// composer is unambiguous. A partial selection may sit between embeds.
    static func slackRun(_ leaf: String, in value: String, contains selection: NSRange) -> Bool {
        guard !leaf.isEmpty, selection.length > 0 else { return false }
        let source = value as NSString
        if WritingSelectionCopy.matches(leaf, selected: value) {
            return NSIntersectionRange(NSRange(location: 0, length: source.length), selection) == selection
        }
        let first = source.range(of: leaf, options: .literal)
        return first.location != NSNotFound && NSIntersectionRange(first, selection) == selection &&
            first == source.range(of: leaf, options: [.literal, .backwards])
    }

    private func hasPlainSlackRun(in composer: AXUIElement, value: String, containing selection: NSRange) -> Bool {
        var pending = [composer]
        var visited = 0
        while let node = pending.popLast(), visited < 128 {
            visited += 1
            if !CFEqual(node, composer) {
                if let subrole = slackAXValue(kAXSubroleAttribute, in: node) as? String,
                   !["AXUnknown", "AXParagraph"].contains(subrole) { continue }
                let role = slackAXValue(kAXRoleAttribute, in: node) as? String
                if role == kAXStaticTextRole {
                    if let leaf = stringValue(of: node), Self.slackRun(leaf, in: value, contains: selection) { return true }
                    continue
                }
                guard role == kAXGroupRole || role == "AXParagraph" else { continue }
            }
            let children = slackAXValue(kAXChildrenAttribute, in: node) as? [AnyObject] ?? []
            pending.append(contentsOf: children.prefix(128 - visited).reversed().compactMap(Self.axUIElement(from:)))
        }
        return false
    }

    private func plainSlackFormatting(near composer: AXUIElement) -> Bool? {
        func children(of node: AXUIElement) -> [AXUIElement] {
            (slackAXValue(kAXChildrenAttribute, in: node) as? [AnyObject] ?? []).compactMap(Self.axUIElement(from:))
        }
        func label(of node: AXUIElement) -> String? {
            for attribute in [kAXTitleAttribute, kAXDescriptionAttribute] {
                if let value = slackAXValue(attribute, in: node) as? String, !value.isEmpty { return value }
            }
            return nil
        }
        var node = composer
        for _ in 0..<4 {
            guard let parent = Self.axUIElement(from: slackAXValue(kAXParentAttribute, in: node)) else { return nil }
            node = parent
            if let toolbar = children(of: node).first(where: {
                slackAXValue(kAXRoleAttribute, in: $0) as? String == kAXToolbarRole && label(of: $0) == "Formatting"
            }) {
                let entries = children(of: toolbar).flatMap { child in [child] + children(of: child) }
                var values: [String: Int] = [:]
                for item in entries {
                    guard let name = label(of: item), Self.slackFormattingControls.contains(name) || name == "Divider",
                          let value = slackAXValue(kAXValueAttribute, in: item) as? NSNumber else { continue }
                    values[name] = value.intValue
                }
                return Self.slackFormattingIsOff(values)
            }
        }
        return nil
    }

    private static func hasRichText(_ text: NSAttributedString, monospaceIsRich: Bool) -> Bool {
        var rich = false
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, _, stop in
            let keys: [NSAttributedString.Key] = [.link, .attachment, .underlineStyle, .strikethroughStyle,
                .init(kAXLinkTextAttribute.takeUnretainedValue() as String),
                .init(kAXAttachmentTextAttribute.takeUnretainedValue() as String),
                .init("AXUnderline"), .init("AXStrikethrough")]
            let font = attributes[.font] as? NSFont
            let traits = font.map { NSFontManager.shared.traits(of: $0) } ?? []
            let axFont = attributes[.init("AXFont")] as? [String: Any]
            let axFontName = (axFont?["AXFontName"] as? String)?.lowercased() ?? ""
            rich = keys.contains { key in
                guard let value = attributes[key] else { return false }
                return (value as? NSNumber)?.intValue != 0
            } || !traits.intersection([.boldFontMask, .italicFontMask]).isEmpty
                || ["bold", "italic", "oblique"].contains(where: axFontName.contains)
                || (monospaceIsRich && (traits.contains(.fixedPitchFontMask) || axFontName.contains("mono")))
            if rich { stop.pointee = true }
        }
        return rich
    }

    private func selectedTextRange(of element: AXUIElement) -> CFRange? {
        var object: AnyObject?
        var range = CFRange()
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &object) == .success,
              let value = Self.axValue(from: object), AXValueGetValue(value, .cfRange, &range) else { return nil }
        return range
    }

    /// The caret's position in `fullText` (Chromium leaves paragraph breaks out
    /// of the position it reports); nil while there is a selection.
    func caretLocation(of element: AXUIElement, in fullText: String) -> Int? {
        guard let range = selectedTextRange(of: element), range.length == 0 else { return nil }
        return fullText.isEmpty ? 0 : adjustedCaretLocation(in: fullText, reportedLocation: range.location, element: element)
    }

    /// A word pick is a single editor transaction. Never probe or paste the
    /// containing draft: its mentions, other occurrences and styles belong to Slack.
    func replaceSlackWord(_ word: String, with replacement: String, in element: AXUIElement,
                          range: CFRange, fieldValue: String) -> Bool {
        let span = NSRange(location: range.location, length: range.length)
        guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == Self.slackBundleIdentifier,
              let focused = focusedEditableElement(in: app), CFEqual(focused, element),
              stringValue(of: element) == fieldValue,
              range.location >= 0, range.length == word.utf16.count, range.length > 0,
              range.location <= fieldValue.utf16.count - range.length,
              (fieldValue as NSString).substring(with: span) == word,
              let previous = selectedTextRange(of: element) else { return false }
        let expected = (fieldValue as NSString).replacingCharacters(in: span, with: replacement)
        var applied = false
        defer {
            if !applied, replacementTargetIsCurrent(element, before: fieldValue, range: range) {
                _ = selectRange(previous, in: element)
            }
        }
        guard selectSlackWord(word, range: range, in: element, field: fieldValue),
              replacementTargetIsCurrent(element, before: fieldValue, range: range) else { return false }
        // The selected fragment itself carries the native styles if Slack supplies them.
        let result = pasteReplacementVerified(replacement, in: element, range: range, expectedBefore: fieldValue,
                                             expectedFull: expected, slackWord: word)
        applied = result == .posted
        return applied
    }

    @discardableResult
    public func replaceText(
        in element: AXUIElement?,
        targetRange: CFRange,
        replacementText: String,
        isSelection: Bool,
        expectedText: String? = nil
    ) -> Bool {
        replaceText(in: element, targetRange: targetRange, replacementText: replacementText,
                    isSelection: isSelection, expectedText: expectedText, writingDraft: nil)
    }

    func replaceText(
        in element: AXUIElement?,
        targetRange: CFRange,
        replacementText: String,
        isSelection: Bool,
        expectedText: String? = nil,
        writingDraft: (any WritingDraft)?,
        allowWholeFieldFallback: Bool = true
    ) -> Bool {
        lastReplaceLog.removeAll()
        // Every exit leaves its steps in the log (user text cut off): a refused
        // replace in a generic editor shows nothing on screen.
        defer {
            // Cut at the first quoted value: user text can contain quotes itself.
            let steps = lastReplaceLog.map { $0.components(separatedBy: "='").first ?? "" }
            Logger(subsystem: "com.uday.loki", category: "writing").notice("replace: \(steps.joined(separator: " → "), privacy: .public)")
        }
        guard !replacementText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            lastReplaceLog.append("replaceText aborted: blank replacementText")
            return false
        }
        lastReplaceLog.append("replaceText start: targetRange=(\(targetRange.location), \(targetRange.length)) isSelection=\(isSelection) replacement='\(replacementText)' hasElement=\(element != nil)")
        var success = false
        var selOk = false

        if let el = element {
            let before = stringValue(of: el)
            var effectiveRange = targetRange
            var expectedFull: String? = nil
            var pid: pid_t = 0
            let requiresVerifiedPaste = AXUIElementGetPid(el, &pid) == .success &&
                WritingEditor(bundleIdentifier: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier) != .generic
            guard !requiresVerifiedPaste || before != nil else {
                lastReplaceLog.append("replaceText aborted: field value unreadable")
                return false
            }

            if let draft = writingDraft {
                guard requiresVerifiedPaste, let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier == pid,
                      let focused = focusedEditableElement(in: app), CFEqual(focused, el),
                      let before, expectedText == draft.original,
                      let paste = draft.paste(for: replacementText),
                      let verified = Self.verifiedTargetRange(before: before, range: targetRange, expected: draft.original),
                      verified.location == targetRange.location, verified.length == targetRange.length,
                      selectRangeInElement(verified, in: el, fullText: before) else { return false }
                let expected = (before as NSString).replacingCharacters(in: NSRange(location: verified.location, length: verified.length),
                                                                         with: replacementText)
                return pasteReplacementVerified(replacementText, in: el, range: verified, expectedBefore: before, expectedFull: expected,
                                                preparedPaste: paste) == .posted
            }

            if let before = before {
                if targetRange.length > 0, let expectedText, !expectedText.isEmpty {
                    guard let verified = Self.verifiedTargetRange(before: before, range: targetRange, expected: expectedText) else {
                        lastReplaceLog.append("replaceText aborted: target range stale")
                        NSSound.beep()
                        return false
                    }
                    effectiveRange = verified
                } else {
                    let nsBefore = before as NSString
                    let clampedLoc = max(0, min(targetRange.location, nsBefore.length))
                    let clampedLen = max(0, min(targetRange.length, nsBefore.length - clampedLoc))
                    effectiveRange = CFRange(location: clampedLoc, length: clampedLen)
                }
                let nsBefore = before as NSString
                expectedFull = nsBefore.replacingCharacters(
                    in: NSRange(location: effectiveRange.location, length: effectiveRange.length),
                    with: replacementText
                )
                let selected = nsBefore.substring(with: NSRange(location: effectiveRange.location, length: effectiveRange.length))
                let plainNew = ProofreadingFormat.isPlainWritingText(replacementText)
                let plainOld = ProofreadingFormat.isPlainWritingText(selected)
                guard plainNew, plainOld,
                      requiresVerifiedPaste || isPlainWritingRange(in: el, range: effectiveRange, text: selected, probeSlack: true) else {
                    lastReplaceLog.append("Replacement requires a plain-text selection: newTextPlain=\(plainNew) oldTextPlain=\(plainOld) (both true: the field reports styled text)")
                    return false
                }

            }

            // Setting the whole field can turn a rich timecode into ordinary text.
            // Only replace a selection the host confirms contains the comment.
            if let before, let prefix = Self.timestampPrefix.firstMatch(in: before, range: NSRange(before.startIndex..., in: before)),
               effectiveRange.location >= NSMaxRange(prefix.range) || writingStart(in: before, element: el) > 0 {
                guard effectiveRange.location >= NSMaxRange(prefix.range),
                      selectRangeInElement(effectiveRange, in: el, fullText: before),
                      exactSelection(effectiveRange, in: el, fullText: before)
                else {
                    lastReplaceLog.append("replaceText aborted: could not select the comment after its timecode")
                    return false
                }
                var pid: pid_t = 0
                if !requiresVerifiedPaste, AXUIElementGetPid(el, &pid) == .success, NSWorkspace.shared.frontmostApplication?.processIdentifier != pid,
                   AXUIElementSetAttributeValue(el, kAXSelectedTextAttribute as CFString, replacementText as CFString) == .success {
                    // An inactive editor can accept the edit without taking focus.
                    // Once dispatched, never paste a second time.
                    return stringValue(of: el) == expectedFull
                }
                switch pasteReplacementVerified(replacementText, in: el, range: effectiveRange,
                                                expectedBefore: before, expectedFull: expectedFull) {
                case .posted: return true
                case .declined: return false
                case .notPosted:
                    guard !requiresVerifiedPaste else { return false }
                    guard replacementTargetIsCurrent(el, before: before, range: effectiveRange) else { return false }
                    guard AXUIElementSetAttributeValue(el, kAXSelectedTextAttribute as CFString, replacementText as CFString) == .success else { return false }
                    return stringValue(of: el) == expectedFull
                }
            }

            selOk = selectRangeInElement(effectiveRange, in: el, fullText: before)
            lastReplaceLog.append("selectRange1=\(selOk)")
            if selOk {
                let pasteResult = pasteReplacementVerified(replacementText, in: el, range: effectiveRange,
                                                           expectedBefore: before, expectedFull: expectedFull)
                lastReplaceLog.append("pasteReplacementVerified=\(String(describing: pasteResult))")
                if pasteResult == .posted {
                    success = true
                } else if pasteResult == .declined {
                    lastReplaceLog.append("replaceText aborted: paste destination changed")
                    return false
                } else if !requiresVerifiedPaste, let before, replacementTargetIsCurrent(el, before: before, range: effectiveRange),
                          selectRangeInElement(effectiveRange, in: el, fullText: before),
                          replacementTargetIsCurrent(el, before: before, range: effectiveRange),
                          AXUIElementSetAttributeValue(el, kAXSelectedTextAttribute as CFString, replacementText as CFString) == .success {
                    // Verify kAXSelectedTextAttribute actually mutated the value:
                    // Chromium/Electron (Slack) returns .success as a no-op on contenteditable.
                    let afterSel = stringValue(of: el)
                    if (afterSel != nil && afterSel != before) || afterSel == expectedFull {
                        lastReplaceLog.append("fallback kAXSelectedTextAttribute verified")
                        success = true
                        var caretRange = CFRange(
                            location: effectiveRange.location + replacementText.utf16.count,
                            length: 0
                        )
                        if let caretVal = AXValueCreate(.cfRange, &caretRange) {
                            _ = AXUIElementSetAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, caretVal)
                        }
                    } else {
                        lastReplaceLog.append("fallback kAXSelectedTextAttribute was a no-op (value unchanged)")
                    }
                }
            } else if isSelection, !requiresVerifiedPaste {
                guard let before, replacementTargetIsCurrent(el, before: before, range: effectiveRange) else { return false }
                let err = AXUIElementSetAttributeValue(el, kAXSelectedTextAttribute as CFString, replacementText as CFString)
                let afterSel = stringValue(of: el)
                lastReplaceLog.append("isSelection fallback kAXSelectedTextAttribute err=\(err.rawValue)")
                if err == .success, (afterSel != nil && afterSel != before) || afterSel == expectedFull {
                    success = true
                }
            }

            // Chromium/Electron may reject selected-text writes; use the
            // computed full value only if the original field and source still match.
            if !success, allowWholeFieldFallback, !requiresVerifiedPaste, let expectedFull {
                guard let before, replacementTargetIsCurrent(el, before: before, range: effectiveRange) else { return false }
                let valErr = AXUIElementSetAttributeValue(el, kAXValueAttribute as CFString, expectedFull as CFString)
                let afterVal = stringValue(of: el)
                lastReplaceLog.append("fallback kAXValueAttribute err=\(valErr.rawValue) afterVal='\(afterVal ?? "nil")'")
                if valErr == .success, (afterVal == expectedFull || (afterVal != nil && afterVal != before)) {
                    success = true
                    var caretRange = CFRange(
                        location: effectiveRange.location + replacementText.utf16.count,
                        length: 0
                    )
                    if let caretVal = AXValueCreate(.cfRange, &caretRange) {
                        _ = AXUIElementSetAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, caretVal)
                    }
                }
            }
        }

        // With no captured AX element, retain the generic paste path. Captured
        // elements must use a verified paste or a revalidated local AX write.
        if !success {
            if Self.shouldPasteFallback(hasElement: element != nil) {
                lastReplaceLog.append("calling pasteViaClipboard")
                pasteViaClipboard(text: replacementText)
                success = true
            } else {
                lastReplaceLog.append("paste fallback skipped: target not selectable")
                NSSound.beep()
            }
        }
        lastReplaceLog.append("replaceText end: success=\(success) currentVal='\(element.flatMap { stringValue(of: $0) } ?? "nil")'")
        return success
    }

    internal func selectRange(_ range: CFRange, in element: AXUIElement) -> Bool {
        var mutableRange = range
        guard let rangeVal = AXValueCreate(.cfRange, &mutableRange) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, rangeVal) == .success
    }

    var pendingPasteboardSnapshot: [NSPasteboardItem]? {
        didSet { if pendingPasteboardSnapshot != nil && oldValue == nil { borrowStartedAt = Date() } }
    }
    private var borrowStartedAt = Date.distantPast
    var isCapturingSelection = false
    /// Called just before Loki borrows the clipboard (clipboard history
    /// records a copy made a moment earlier, before it's swapped out).
    public var willBorrowPasteboard: (() -> Void)?

    /// The clipboard change count Loki's own restore left: that change puts
    /// back what was there, it isn't a new copy (clipboard history skips it).
    public internal(set) var lastRestoreChangeCount = -1

    /// True while Loki has its own text on the clipboard and will put yours
    /// back (paste-and-restore), or is reading a selection with ⌘C. Clipboard
    /// history skips changes in that window. Capped at 5 s so a missed
    /// restore can never switch history off.
    public var isBorrowingPasteboard: Bool {
        isCapturingSelection
            || (pendingPasteboardSnapshot != nil && Date().timeIntervalSince(borrowStartedAt) < 5)
    }
    var lastOwnPasteboardChangeCount: Int = -1
    var pasteboardRestoreWorkItem: DispatchWorkItem?

    private func selectedTextForVerification(in element: AXUIElement) -> String? {
        var value: AnyObject?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &value) == .success,
           let text = value as? String, !text.isEmpty { return text }
        // Some Electron editors expose their actual selection only through a text marker.
        guard AXUIElementCopyAttributeValue(element, "AXSelectedTextMarkerRange" as CFString, &value) == .success,
              let marker = value,
              AXUIElementCopyParameterizedAttributeValue(element, "AXStringForTextMarkerRange" as CFString,
                                                         marker, &value) == .success else { return nil }
        return value as? String
    }

    func exactSelection(_ range: CFRange, in element: AXUIElement, fullText: String) -> Bool {
        var selected: AnyObject?
        var actualRange = CFRange()
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &selected) == .success,
              let rangeValue = Self.axValue(from: selected), AXValueGetValue(rangeValue, .cfRange, &actualRange) else { return false }
        if range.length == 0 { return actualRange.location == range.location && actualRange.length == 0 }
        guard actualRange.length > 0, let text = selectedTextForVerification(in: element),
              let resolved = Self.resolveSelection(in: fullText, reportedRange: actualRange, reportedText: text),
              resolved.range.location == range.location, resolved.range.length == range.length,
              range.location >= 0, range.location <= (fullText as NSString).length - range.length else { return false }
        return resolved.text == (fullText as NSString).substring(with: NSRange(location: range.location, length: range.length))
    }

    /// Selects `range` (expressed in `fullText` UTF-16 coordinates) inside `element`
    /// and waits briefly for async Chromium/Electron renderers (Slack) to commit
    /// the selection before returning.
    internal func selectRangeInElement(_ range: CFRange, in element: AXUIElement, fullText: String?) -> Bool {
        var desiredRange = range
        var expectedSub: String? = nil

        if let fullText = fullText, !fullText.isEmpty {
            let nsFull = fullText as NSString
            let clampedLoc = max(0, min(range.location, nsFull.length))
            let clampedLen = max(0, min(range.length, nsFull.length - clampedLoc))
            desiredRange = CFRange(location: clampedLoc, length: clampedLen)
            if clampedLen > 0 {
                expectedSub = nsFull.substring(with: NSRange(location: clampedLoc, length: clampedLen))
            }
        }

        func currentAXRange() -> CFRange? {
            var rObj: AnyObject?
            guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rObj) == .success,
                  let axVal = Self.axValue(from: rObj) else { return nil }
            var r = CFRange(location: -1, length: -1)
            return AXValueGetValue(axVal, .cfRange, &r) ? r : nil
        }

        func currentAXSelectedText() -> String? {
            var tObj: AnyObject?
            guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &tObj) == .success else { return nil }
            return tObj as? String
        }

        // If the element already has the exact selection, no need to disturb it.
        if let cur = currentAXRange(), cur.location == desiredRange.location && cur.length == desiredRange.length {
            if desiredRange.length == 0 || currentAXSelectedText() == expectedSub {
                return true
            }
        }

        guard selectRange(desiredRange, in: element) else { return false }

        // Poll up to 80ms for async Chromium/Electron IPC to reflect the new selection.
        let deadline = Date().addingTimeInterval(0.08)
        while Date() < deadline {
            if let cur = currentAXRange(), cur.location == desiredRange.location && cur.length == desiredRange.length {
                if desiredRange.length == 0 {
                    return true
                }
                if let expectedSub = expectedSub, let actual = currentAXSelectedText() {
                    if actual == expectedSub || actual.replacingOccurrences(of: "\n", with: "") == expectedSub.replacingOccurrences(of: "\n", with: "") {
                        return true
                    }
                } else {
                    return true
                }
            }
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.005))
        }

        // If multi-paragraph Chromium `<p>` newlines or inline emoji `<img>` nodes
        // shifted the DOM range, try newline-adjusted or clampedAXLength range.
        if let fullText = fullText, !fullText.isEmpty, desiredRange.length > 0 {
            let nsFull = fullText as NSString
            var nlBefore = 0
            for i in 0..<desiredRange.location {
                if nsFull.character(at: i) == 10 { nlBefore += 1 }
            }
            var nlInside = 0
            for i in desiredRange.location..<(desiredRange.location + desiredRange.length) {
                if nsFull.character(at: i) == 10 { nlInside += 1 }
            }
            if nlBefore > 0 || nlInside > 0 {
                let adjusted = CFRange(
                    location: max(0, desiredRange.location - nlBefore),
                    length: max(0, desiredRange.length - nlInside)
                )
                if selectRange(adjusted, in: element) {
                    let adjDeadline = Date().addingTimeInterval(0.05)
                    while Date() < adjDeadline {
                        if let cur = currentAXRange(), cur.location == adjusted.location && cur.length == adjusted.length {
                            return true
                        }
                        _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.005))
                    }
                }
            }

            // If full-field selection is requested and Chromium converted emojis to inline
            // `<img>` nodes (changing DOM selection length), select all via Cmd+A or AX length.
            if desiredRange.location == 0 && desiredRange.length >= nsFull.length {
                if (currentAXRange()?.length ?? 0) == 0 {
                    simulateKeyEvent(keyCode: KeyboardLayout.keyCode(for: "a", ansi: 0), flags: .maskCommand) // Cmd+A
                    let cmdADeadline = Date().addingTimeInterval(0.06)
                    while Date() < cmdADeadline {
                        if let cur = currentAXRange(), cur.length > 0 {
                            return true
                        }
                        _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.005))
                    }
                }
            }
        }

        return true
    }

    internal func stringValue(of element: AXUIElement) -> String? {
        var valueObj: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valueObj) == .success else { return nil }
        return valueObj as? String
    }

    private static let codexComposerHint = "Work with Codex"

    static func isWritingPlaceholder(_ value: String, placeholder: String?, characterCount: Int?,
                                     selection: CFRange, isCodex: Bool = false) -> Bool {
        guard !value.isEmpty, selection.location == 0, selection.length == 0 else { return false }
        let matchesHint = value == placeholder || (isCodex && value == codexComposerHint)
        return matchesHint && (characterCount == nil || characterCount == 0)
    }

    private func isWritingPlaceholder(_ value: String, in element: AXUIElement, selection: CFRange) -> Bool {
        guard !value.isEmpty, selection.location == 0, selection.length == 0 else { return false }

        var hintObject: AnyObject?
        AXUIElementCopyAttributeValue(element, kAXPlaceholderValueAttribute as CFString, &hintObject)
        let hint = hintObject as? String

        // Codex can expose its empty composer hint as the field value.
        var isCodex = false
        if hint != value, value == Self.codexComposerHint {
            var pid: pid_t = 0
            if AXUIElementGetPid(element, &pid) == .success {
                isCodex = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.openai.codex"
            }
        }
        guard hint == value || isCodex else { return false }

        var countObject: AnyObject?
        AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString, &countObject)
        var characterCount = (countObject as? NSNumber)?.intValue
        if characterCount == nil {
            var firstCharacter = CFRange(location: 0, length: 1)
            if let range = AXValueCreate(.cfRange, &firstCharacter) {
                var textObject: AnyObject?
                if AXUIElementCopyParameterizedAttributeValue(
                    element, kAXStringForRangeParameterizedAttribute as CFString, range, &textObject
                ) == .success {
                    characterCount = (textObject as? String)?.utf16.count
                }
            }
        }
        return Self.isWritingPlaceholder(value, placeholder: hint, characterCount: characterCount,
                                         selection: selection, isCodex: isCodex)
    }

    /// Pastes `text` over the element's current selection. A posted event is
    /// final even when Chromium reports its value late; a declined destination
    /// aborts the replacement, while event-construction failure may use a
    /// freshly revalidated AX fallback.
    private func pasteReplacementVerified(_ replacement: String, in element: AXUIElement, range wordRange: CFRange,
                                         expectedBefore: String?, expectedFull: String? = nil,
                                         preparedPaste initialPaste: WritingPaste? = nil,
                                         slackWord: String? = nil) -> VerifiedPasteResult {
        var preparedPaste = initialPaste
        var range = wordRange
        var text = replacement
        var restorePartialSelection = false
        // Verification needs a readable value; without one, don't gamble.
        guard let before = stringValue(of: element) else {
            lastReplaceLog.append("pasteVerified: stringValue(before) is nil")
            return .notPosted
        }
        defer {
            if restorePartialSelection, let slackWord,
               replacementTargetIsCurrent(element, before: before, range: range) {
                _ = selectSlackWord(slackWord, range: wordRange, in: element, field: before)
            }
        }
        guard Self.sourceMatchesCapturedValue(expected: expectedBefore, current: before) else {
            lastReplaceLog.append("pasteVerified: source changed before paste setup")
            return .declined
        }

        // Cmd+V only reaches the frontmost app.
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        guard let app = NSRunningApplication(processIdentifier: pid) else {
            lastReplaceLog.append("pasteVerified: no NSRunningApplication for pid \(pid)")
            return .notPosted
        }
        lastReplaceLog.append("pasteVerified: before='\(before)' app=\(app.localizedName ?? "") isActive=\(app.isActive)")
        if !app.isActive {
            app.activate()
            let settle = Date().addingTimeInterval(0.25)
            while !app.isActive && Date() < settle {
                _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.005))
            }
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.03))
            lastReplaceLog.append("pasteVerified: after activate app.isActive=\(app.isActive)")
            _ = AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            // Activation may have moved focus; reassert the range.
            guard app.isActive, selectRangeInElement(range, in: element, fullText: before) else {
                lastReplaceLog.append("pasteVerified: re-selectRange failed")
                return .declined
            }
            guard stringValue(of: element) == before else {
                lastReplaceLog.append("pasteVerified: source changed while restoring selection")
                return .declined
            }
        }

        guard exactSelection(range, in: element, fullText: before) else {
            lastReplaceLog.append("pasteVerified: the field does not show the range as selected, range=(\(range.location), \(range.length)) reported=(\(selectedTextRange(of: element).map { "\($0.location), \($0.length)" } ?? "none")) fieldLen=\((before as NSString).length) lineBreaks=\(before.filter(\.isNewline).count)")
            return .declined
        }
        if let word = slackWord {
            guard app.bundleIdentifier == Self.slackBundleIdentifier,
                  let copied = captureSelectionPasteboard(shouldCopy: { self.replacementTargetIsCurrent(element, before: before, range: range) }),
                  WritingSelectionCopy.matches(copied.text, selected: word),
                  replacementTargetIsCurrent(element, before: before, range: range) else { return .declined }
            if let native = copied.chromium {
                let local = NSRange(location: 0, length: word.utf16.count)
                guard let draft = SlackRichDraft.wordFragment(native, matching: word),
                      let preview = draft.replacingSpelling(in: local, with: text),
                      let paste = draft.paste(for: preview) else { return .declined }
                preparedPaste = paste
            } else if let html = copied.html, SlackTextParser.hasRichComposerHTML(html) {
                guard let updated = SlackTextParser.replacingHTMLWord(word, with: text, in: html) else { return .declined }
                preparedPaste = .slackHTMLWord(updated)
                // Chromium may normalize adjacent spaces when replacing an entire
                // styled span. Keep the shared edge characters in the editor.
                if word.count > 2, text.count > 2, word.first == text.first, word.last == text.last {
                    let middle = String(word.dropFirst().dropLast())
                    let correction = String(text.dropFirst().dropLast())
                    let inner = CFRange(location: range.location + String(word.prefix(1)).utf16.count,
                                        length: middle.utf16.count)
                    guard let styled = SlackTextParser.replacingHTMLWord(word, with: correction, in: html),
                          selectSlackWord(middle, range: inner, in: element, field: before) else { return .declined }
                    preparedPaste = .slackHTMLWord(styled)
                    range = inner
                    text = correction
                    restorePartialSelection = true
                }
            } else {
                guard isPlainWritingRange(in: element, range: range, text: word, probeSlack: true, selectionCopy: copied) else { return .declined }
                preparedPaste = .plain
            }
            // Electron publishes copy-handler DOM mutations to AX after the
            // clipboard changes. Recheck across a render cycle before dispatch.
            let settleUntil = ContinuousClock.now + .milliseconds(50)
            repeat {
                _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.008))
                guard replacementTargetIsCurrent(element, before: before, range: range) else { return .declined }
            } while ContinuousClock.now < settleUntil
        } else if case .slack(let original, _) = preparedPaste {
            guard app.bundleIdentifier == Self.slackBundleIdentifier,
                  let copied = captureSelectionPasteboard(shouldCopy: { self.replacementTargetIsCurrent(element, before: before, range: range) }),
                  let data = copied.chromium, let json = SlackRichDraft.deltaJSON(in: data),
                  let document = try? JSONSerialization.jsonObject(with: json) as? NSDictionary,
                  original.isEqual(document) else { return .declined }
        } else if WritingEditor(bundleIdentifier: app.bundleIdentifier) != .generic {
            let selection = (before as NSString).substring(with: NSRange(location: range.location, length: range.length))
            guard isPlainWritingRange(in: element, range: range, text: selection, probeSlack: true) else { return .declined }
        }

        let pb = NSPasteboard.general
        willBorrowPasteboard?()
        if pendingPasteboardSnapshot == nil || pb.changeCount != lastOwnPasteboardChangeCount {
            pendingPasteboardSnapshot = Self.snapshotPasteboard(pb)
        }
        pasteboardRestoreWorkItem?.cancel()
        pb.clearContents()
        if case .slack(_, let richPayload) = preparedPaste {
            // Chromium dispatches the standard text and custom data as one
            // clipboard item. Slack can inspect the text before reading its delta.
            guard let item = SlackRichDraft.pasteboardItem(for: text, native: richPayload),
                  pb.writeObjects([item]) else {
                lastOwnPasteboardChangeCount = pb.changeCount
                schedulePasteboardRestore(after: 0)
                return .declined
            }
        } else if case .slackHTMLWord(let styledWordHTML) = preparedPaste {
            let item = NSPasteboardItem()
            guard item.setString(text, forType: .string), item.setString(styledWordHTML, forType: .html),
                  pb.writeObjects([item]) else {
                lastOwnPasteboardChangeCount = pb.changeCount
                schedulePasteboardRestore(after: 0)
                return .declined
            }
        } else {
            pb.setString(text, forType: .string)
        }
        let stagedChangeCount = pb.changeCount
        lastOwnPasteboardChangeCount = stagedChangeCount
        var destinationDeclined = false
        let shouldDispatch: @MainActor @Sendable () -> Bool = { [weak self] in
            guard let self, let focused = self.focusedEditableElement(in: app) else {
                destinationDeclined = true
                return false
            }
            var focusedPID: pid_t = 0
            guard AXUIElementGetPid(focused, &focusedPID) == .success,
                  app.isActive,
                  Self.canPostReplacementPaste(
                    targetPID: pid,
                    frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                    focusedPID: focusedPID,
                    sameElement: CFEqual(focused, element),
                    sourceMatches: self.stringValue(of: element) == before,
                    selectionMatches: self.exactSelection(range, in: element, fullText: before),
                    stagedChangeCount: stagedChangeCount,
                    currentChangeCount: pb.changeCount
                  ),
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  app.isActive,
                  pb.changeCount == stagedChangeCount else {
                destinationDeclined = true
                return false
            }
            return true
        }
        let posted: Bool
        posted = simulateKeyEvent(keyCode: KeyboardLayout.keyCode(for: "v", ansi: 9), flags: .maskCommand,
                                  targetPID: app.bundleIdentifier == "com.apple.TextEdit" ? pid : nil,
                                  shouldPost: shouldDispatch)
        guard posted else {
            lastReplaceLog.append("pasteVerified: ⌘V not sent, destinationChanged=\(destinationDeclined)")
            if lastOwnPasteboardChangeCount == stagedChangeCount {
                schedulePasteboardRestore(after: 0)
            }
            return destinationDeclined ? .declined : .notPosted
        }
        restorePartialSelection = false

        let beforeLength = (before as NSString).length
        let expectedLength = beforeLength - range.length + text.utf16.count
        var landed = false
        var transformed = false
        // Browsers and Electron apps can take well over 0.3 s to apply a
        // paste; giving up early made the AX fallback write the text again
        // and the late paste then duplicated it.
        let deadline = Date().addingTimeInterval(Self.pasteLandTimeout)
        while Date() < deadline {
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.005))
            if let now = stringValue(of: element) {
                if let expectedFull = expectedFull, now == expectedFull {
                    landed = true
                    break
                }
                let nowLength = (now as NSString).length
                if nowLength == expectedLength {
                    if range.location + text.utf16.count <= nowLength,
                       (now as NSString).substring(with: NSRange(location: range.location, length: text.utf16.count)) == text {
                        landed = true
                        break
                    }
                } else if now != before && abs(nowLength - expectedLength) <= 2 {
                    // Host transformed smart quotes/punctuation without failing to replace the selection.
                    transformed = true
                }
            }
        }
        let after = stringValue(of: element)
        lastReplaceLog.append("pasteVerified: beforeLen=\(beforeLength) expectedLen=\(expectedLength) nowLen=\(textLength(of: element) ?? -1) landed=\(landed) transformed=\(transformed) afterVal='\(after ?? "nil")'")

        defer { if pendingPasteboardSnapshot != nil { schedulePasteboardRestore() } }

        // ⌘V reached the active app: trust it. The read-back above is only
        // diagnostic — Chromium/Electron (Slack) report the field's text late,
        // so "unchanged" after a second was wrong, the AX fallbacks and a
        // second ⌘V ran, and the text appeared twice.
        lastReplaceLog.append("pasteVerified: readBackConfirmed=\(landed || transformed || after != before)")
        if preparedPaste != nil {
            guard let after, after == expectedFull else { return .declined }
            switch preparedPaste {
            case .slack, .slackHTMLWord:
                let inserted = CFRange(location: range.location, length: text.utf16.count)
                var hostRanges = [inserted]
                if slackWord != nil, let leaf = editorWord(in: element, field: after, range: inserted, word: text) {
                    hostRanges.append(leaf.renderer)
                }
                guard let caret = selectedTextRange(of: element), app.isActive,
                      hostRanges.contains(where: { candidate in
                          (caret.length == 0 && caret.location == candidate.location + candidate.length) ||
                          (caret.length == candidate.length && caret.location == candidate.location)
                      }),
                      let focused = focusedEditableElement(in: app), CFEqual(focused, element),
                      (slackWord != nil ? selectSlackWord(text, range: inserted, in: element, field: after)
                                        : selectRangeInElement(inserted, in: element, fullText: after)) else { return .declined }
                defer {
                    if replacementTargetIsCurrent(element, before: after, range: inserted) {
                        _ = selectRange(caret, in: element)
                    }
                }
                let copy = captureSelectionPasteboard(shouldCopy: { self.replacementTargetIsCurrent(element, before: after, range: inserted) })
                if case .slackHTMLWord(let styledWordHTML) = preparedPaste {
                    guard let html = copy?.html,
                          SlackTextParser.replacingHTMLWord(text, with: text, in: html) == styledWordHTML else { return .declined }
                } else if case .slack(_, let richPayload) = preparedPaste {
                    guard let actual = copy?.chromium,
                          SlackRichDraft.sameOperations(actual, richPayload, word: slackWord == nil ? nil : text) else { return .declined }
                }
            case .plain, nil: break
            }
        }
        return .posted
    }

    private func simulateKeyEvent(toPID pid: pid_t, keyCode: CGKeyCode, flags: CGEventFlags,
                                  shouldPost: () -> Bool) -> Bool {
        let unwantedModifiers: CGEventFlags = [.maskAlternate, .maskShift, .maskControl]
        let releaseDeadline = Date().addingTimeInterval(0.06)
        while Date() < releaseDeadline {
            if CGEventSource.flagsState(.combinedSessionState).intersection(unwantedModifiers).isEmpty { break }
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.005))
        }
        guard shouldPost() else { return false }
        let source = CGEventSource(stateID: .privateState)
        let cleanFlags = flags.subtracting(unwantedModifiers)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else { return false }
        down.flags = cleanFlags
        up.flags = cleanFlags
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }

    private func replacementTargetIsCurrent(_ element: AXUIElement, before: String, range: CFRange) -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication,
              let focused = focusedEditableElement(in: app), CFEqual(focused, element),
              stringValue(of: element) == before,
              exactSelection(range, in: element, fullText: before),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else { return false }
        return true
    }

    static let pasteLandTimeout: TimeInterval = 1.0
    static let blindPasteRestoreDelay: TimeInterval = pasteLandTimeout + 0.3

    func schedulePasteboardRestore(after delay: TimeInterval = 0.3) {
        pasteboardRestoreWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            if let snapshot = self.pendingPasteboardSnapshot {
                // Something new was copied after Loki's write: that copy wins,
                // don't overwrite it with the old clipboard.
                if NSPasteboard.general.changeCount == self.lastOwnPasteboardChangeCount {
                    AccessibilityService.restorePasteboard(NSPasteboard.general, snapshot: snapshot)
                    self.lastRestoreChangeCount = NSPasteboard.general.changeCount
                }
                self.pendingPasteboardSnapshot = nil
                self.lastOwnPasteboardChangeCount = -1
            }
            self.pasteboardRestoreWorkItem = nil
        }
        pasteboardRestoreWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

}
