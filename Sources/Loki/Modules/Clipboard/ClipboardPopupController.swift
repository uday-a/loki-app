import AppKit
import Carbon.HIToolbox
import SwiftUI

/// What the popup shows: the search query and which result is chosen.
@Observable
@MainActor
final class ClipboardPopupModel {
    var query = "" {
        didSet {
            let filteredItems = self.results
            select(0, in: filteredItems)
            rewrite = nil              // a rewrite belongs to the item it was made for
            confirmingDeleteID = nil
        }
    }
    private var selectedItemID: UUID? {
        didSet {
            guard selectedItemID != oldValue else { return }
            rewrite = nil
            confirmingDeleteID = nil
        }
    }
    private var fallbackSelection = 0
    /// ⌥1–4: the chosen text rewritten in a tone by the local model.
    struct Rewrite: Equatable {
        /// This request: a cancelled one can never write into the next.
        let id = UUID()
        let itemID: UUID
        let tone: TonePreset
        var text = ""
        var isDone = false
        var failed = false
        /// Why it failed, when it isn't the engine.
        var failureText: String? = nil
    }
    var rewrite: Rewrite?
    /// Return will only copy: opened from Loki's own window.
    var copyOnly = false
    var confirmingDeleteID: UUID? = nil
    /// Bumped on every open, so the list scrolls back to the top.
    var openCount = 0
    /// The history to search; tests and snapshots pass sample items.
    @ObservationIgnored var source: @MainActor () -> [ClipboardItem] = { ClipboardService.shared.orderedItems }

    var results: [ClipboardItem] {
        ClipboardHistory.filter(source(), query: query)
    }

    /// Resolve the selected index against one already-computed list snapshot.
    /// Nil means the highlighted item was removed, so actions must not fall
    /// through to the item that happens to occupy its old position.
    func selection(in results: [ClipboardItem]) -> Int? {
        if let selectedItemID {
            return results.firstIndex(where: { $0.id == selectedItemID })
        }
        guard results.indices.contains(fallbackSelection) else { return nil }
        return fallbackSelection
    }

    func select(_ index: Int, in results: [ClipboardItem]) {
        guard !results.isEmpty else {
            fallbackSelection = 0
            selectedItemID = nil
            return
        }
        fallbackSelection = min(max(0, index), results.count - 1)
        selectedItemID = results[fallbackSelection].id
    }

    /// The rewrite for the chosen row, if it is the one on screen.
    func shownRewrite(in results: [ClipboardItem], selection: Int?) -> Rewrite? {
        guard let rewrite, let selection, results.indices.contains(selection),
              results[selection].id == rewrite.itemID else { return nil }
        return rewrite
    }

    /// Only text can be rewritten in a tone (⌥1–4).
    func canRewriteSelection(in results: [ClipboardItem], selection: Int?) -> Bool {
        guard let selection, results.indices.contains(selection) else { return false }
        return results[selection].kind == .text || results[selection].kind == .richText
    }

    func move(_ delta: Int) {
        let results = results
        let count = results.count
        guard count > 0 else { return }
        let current = selection(in: results) ?? min(fallbackSelection, count - 1)
        select(min(max(0, current + delta), count - 1), in: results)
    }
}

/// The clipboard history popup (⌥V by default). Normally it never takes
/// focus: the app below keeps its caret, and a session key tap
/// owns the keyboard while it's up — typing searches, ↑↓ (⌃N/⌃P)
/// choose, Return pastes (⇧Return as plain text, ⌥Return only copies), ⌘1–9 pastes that item,
/// ⌘P pins it, ⌥1–4 rewrites it in a tone (Return pastes that), ⌥⌫ deletes
/// it, Esc closes.
/// When a tap can't see keys (no Accessibility, Secure Keyboard Entry) or
/// Loki itself is in front, it becomes key instead, without activating Loki.
@MainActor
final class ClipboardPopupController {
    static let shared = ClipboardPopupController()
    static let size = CGSize(width: 440, height: 420)

    enum KeyAction: Equatable {
        case close, paste, pastePlain, copyOnly, togglePin, up, down, deleteBackward, deleteItem
        case quickPaste(Int)          // 1…9
        case rewrite(Int)             // ⌥1…⌥4: tone 1…4
        case type(String)
        case ignore                   // consumed, does nothing (Tab, ←→, F-keys)
        case passThrough              // closes the popup and lets the key through (⌘Tab, ⌘Space…)
    }

    /// Digit row key codes for ⌘1…⌘9 (ANSI: 1 2 3 4 5 6 7 8 9).
    nonisolated private static let digitKeyCodes: [Int64] = [18, 19, 20, 21, 23, 22, 26, 28, 25]

    /// Key codes of the letters used with ⌘/⌃ (P, N), for the current layout:
    /// on Dvorak or Colemak, P isn't ANSI key 35.
    struct LetterKeys: Equatable, Sendable {
        var p: Int64 = 35
        var n: Int64 = 45
    }

    /// The popup's keys. A pure function so the rules are testable.
    nonisolated static func keyAction(keyCode: Int64, flags: CGEventFlags, characters: String,
                                      letters: LetterKeys = LetterKeys()) -> KeyAction {
        let command = flags.contains(.maskCommand), control = flags.contains(.maskControl)
        let option = flags.contains(.maskAlternate)
        switch keyCode {
        case 53: return .close                                    // Esc
        case 36, 76:                                              // Return, keypad Enter
            if option { return .copyOnly }                        // ⌥ copies only
            return flags.contains(.maskShift) ? .pastePlain : .paste
        case 126: return .up
        case 125: return .down
        case 51: return option || command ? .deleteItem : .deleteBackward   // ⌫
        default: break
        }
        if control {
            switch keyCode {
            case letters.n: return .down                          // ⌃N
            case letters.p: return .up                            // ⌃P
            default: return .passThrough
            }
        }
        if command {
            if let index = digitKeyCodes.firstIndex(of: keyCode) { return .quickPaste(index + 1) }
            if keyCode == letters.p { return .togglePin }         // ⌘P
            return .passThrough
        }
        if option, let index = digitKeyCodes.prefix(4).firstIndex(of: keyCode) { return .rewrite(index + 1) }
        if !characters.isEmpty, !characters.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            return .type(characters)
        }
        return .ignore
    }

    let model = ClipboardPopupModel()
    private var panel: KeyablePanel?
    private var monitors: [Any] = []
    private(set) var isPresented = false
    /// Opened from Loki's own window: there's no app below to paste into.
    private var copyOnly = false
    /// The app the popup opened over: a paste only ever goes there.
    private var targetPID: pid_t?
    private var rewriteTask: Task<Void, Never>?
    private var letters = LetterKeys()

    private lazy var keyTap = KeyConsumerTap { [weak self] keyCode, flags, characters, isRepeat in
        self?.handle(keyCode: keyCode, flags: flags, characters: characters, isRepeat: isRepeat) ?? false
    }

    private init() {}

    func toggle() {
        isPresented ? hide() : show()
    }

    func show() {
        guard ClipboardService.shared.isEnabled, !isPresented else { return }
        ClipboardService.shared.pollNow()             // your latest copy is listed
        let panel = makePanelIfNeeded()
        targetPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        letters = LetterKeys(p: Int64(KeyboardLayout.keyCode(for: "p", ansi: 35)),
                             n: Int64(KeyboardLayout.keyCode(for: "n", ansi: 45)))
        model.query = ""
        model.openCount += 1
        copyOnly = NSApp.isActive
        model.copyOnly = copyOnly
        let targetOrigin = origin()
        let targetFrame = NSRect(origin: targetOrigin, size: Self.size)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if reduceMotion {
            panel.alphaValue = 1
            panel.setFrame(targetFrame, display: true)
        } else {
            panel.alphaValue = 0
            panel.setFrame(NSRect(origin: CGPoint(x: targetOrigin.x, y: targetOrigin.y - 4), size: Self.size), display: true)
        }
        isPresented = true

        keyTap.start()
        if keyTap.isActive && !IsSecureEventInputEnabled() && !copyOnly {
            panel.orderFrontRegardless()              // never key: the app below keeps focus
        } else {
            // A tap would see no keys (they'd reach the app below): take key
            // status without activating Loki, and read keys locally.
            keyTap.stop()
            panel.allowsKeyWindow = true
            panel.makeKeyAndOrderFront(nil)
            if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
                let flags = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
                let handled = self?.handle(keyCode: Int64(event.keyCode), flags: flags,
                                           characters: event.characters ?? "", isRepeat: event.isARepeat) ?? false
                return handled ? nil : event
            }) { monitors.append(local) }
        }
        if !reduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = UI.Motion.keyboardEnter
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
                panel.animator().setFrame(targetFrame, display: true)
            }
        }
        if let localClick = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel else { return }
                if event.window !== panel && !panel.frame.contains(NSEvent.mouseLocation) {
                    self.hide()
                }
            }
            return event
        }) { monitors.append(localClick) }
        if let globalClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let frame = self.panel?.frame, !frame.contains(NSEvent.mouseLocation) else { return }
                self.hide()
            }
        }) { monitors.append(globalClick) }
        announce(model.results.isEmpty ? "Clipboard history, empty."
                 : "Clipboard history, \(model.results.count) items. Type to search, arrows to choose, Return to paste.")
    }

    /// `byKey`: closed by a key that's still held — keep swallowing its
    /// repeats until it's released, so they don't reach the app below.
    func hide(byKey: Bool = false, passingKeyThrough: Bool = false) {
        guard isPresented else { return }
        isPresented = false
        InfoTooltipPanel.shared.dismissAll()
        cancelRewrite()
        if passingKeyThrough {
            keyTap.stopWhenReleased(passingActiveKeyThrough: true)
        } else {
            byKey ? keyTap.stopWhenReleased() : keyTap.stop()
        }
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        panel?.allowsKeyWindow = false
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    /// One key from the tap or the local monitor. Returns true when it's ours.
    private func handle(keyCode: Int64, flags: CGEventFlags, characters: String, isRepeat: Bool) -> Bool {
        // The global keyDown monitor never sees swallowed keys, so tell the
        // Right ⌥/⌘ gestures a key went by (else ⌥⌫ twice reads as a double-tap).
        HotkeyManager.shared.interruptGestures()
        // Its own shortcut closes it (else the key would pass on and reopen it);
        // a held shortcut's repeats do nothing.
        let shortcuts = ShortcutStore.shared
        if shortcuts.matchesRegisteredPopupShortcut(.clipboard, keyCode: keyCode, flags: flags) {
            if !isRepeat { hide(byKey: true) }
            return true
        }
        if shortcuts.matchesOtherPopupShortcut(keyCode: keyCode, flags: flags, excluding: .clipboard) {
            hide(passingKeyThrough: true)
            return false
        }
        let action = Self.keyAction(keyCode: keyCode, flags: flags, characters: characters, letters: letters)
        if isRepeat, [.close, .paste, .pastePlain, .copyOnly, .togglePin, .deleteItem, .passThrough].contains(action) {
            return action != .passThrough
        }
        switch action {
        case .close:
            // Esc backs out of a delete confirmation or rewrite first; the next one closes.
            if model.confirmingDeleteID != nil {
                model.confirmingDeleteID = nil
                announce("Cancelled delete")
            } else if model.rewrite != nil {
                cancelRewrite()
            } else {
                hide(byKey: true)
            }
        case .paste, .pastePlain:
            // A tone version replaces the item once it's ready (a rewrite is
            // plain text); while it's writing, wait; if it failed, the original.
            let results = model.results
            let selection = model.selection(in: results)
            if let rewrite = model.shownRewrite(in: results, selection: selection), !rewrite.failed {
                if rewrite.isDone { pasteRewrite(rewrite.text) }
            } else if let selection, results.indices.contains(selection) {
                paste(results[selection], plainText: action == .pastePlain)
            }
        case .copyOnly:
            let results = model.results
            let selection = model.selection(in: results)
            if let rewrite = model.shownRewrite(in: results, selection: selection), rewrite.isDone, !rewrite.failed {
                hide(byKey: true)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(rewrite.text, forType: .string)
                showCopied()
            } else if let selection, results.indices.contains(selection) {
                hide(byKey: true)
                if ClipboardService.shared.copy(results[selection]) { showCopied() }
            }
        case .togglePin: togglePinSelection()
        case .up: model.move(-1); announceSelection()
        case .down: model.move(1); announceSelection()
        case .deleteBackward:
            if !model.query.isEmpty { model.query.removeLast(); announceSelection() }
        case .deleteItem: deleteSelection()
        case .quickPaste(let n):
            let results = model.results
            paste(at: n - 1, in: results)
        case .rewrite(let n):
            if !isRepeat {
                let results = model.results
                let selection = model.selection(in: results)
                if let selection, results.indices.contains(selection) {
                    startRewrite(tone: TonePreset.allCases[n - 1], item: results[selection])
                }
            }
        case .type(let text): model.query += text; announceSelection()
        case .ignore: break
        case .passThrough:
            hide()
            return false
        }
        return true
    }

    func paste(_ item: ClipboardItem, plainText: Bool = false) {
        // Only into the app it opened over; if that's no longer in front (or
        // it was Loki's own window), copy instead of pasting somewhere else.
        let copyOnly = self.copyOnly || NSWorkspace.shared.frontmostApplication?.processIdentifier != targetPID
        hide(byKey: true)
        guard !copyOnly else {
            if ClipboardService.shared.copy(item, plainText: plainText) { showCopied() }
            return
        }
        // Let the panel go before ⌘V, so it lands in the app below.
        let targetPID = self.targetPID
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            ClipboardService.shared.paste(item, plainText: plainText, into: targetPID)
        }
    }

    private func paste(at index: Int, in results: [ClipboardItem]) {
        guard results.indices.contains(index) else { return }
        paste(results[index])
    }

    /// Nothing was pasted, so say what happened instead.
    private func showCopied() {
        FeedbackPill.shared.show("Copied", symbol: "doc.on.doc.fill", tint: UI.clipboardAccent)
    }

    private func togglePinSelection() {
        let results = model.results
        let selection = model.selection(in: results)
        guard let selection, results.indices.contains(selection) else { return }
        cancelRewrite()
        let item = results[selection]
        let id = item.id
        ClipboardService.shared.togglePin(item)
        // Selection is resolved by ID after the pin sort moves the row.
        announce(ClipboardService.shared.items.first { $0.id == id }?.isPinned == true ? "Pinned" : "Unpinned")
    }

    private func deleteSelection() {
        let results = model.results
        let selection = model.selection(in: results)
        guard let selection, results.indices.contains(selection) else { return }
        let target = results[selection]
        if model.confirmingDeleteID == target.id {
            cancelRewrite()
            ClipboardService.shared.delete(target)
            let remaining = model.results
            model.select(min(selection, max(0, remaining.count - 1)), in: remaining)
            announceSelection()
        } else {
            model.confirmingDeleteID = target.id
            announce("Press Option Delete again to delete, or Escape to cancel.")
        }
    }

    // MARK: - Paste in a tone (the local model, same masking as Writing)

    static let maxToneRewriteCharacters = 4_000

    private func startRewrite(tone: TonePreset, item: ClipboardItem) {
        guard item.kind == .text || item.kind == .richText else {
            announce(ClipboardPopupView.rewriteTextOnly)
            return
        }
        cancelRewrite()
        var request = ClipboardPopupModel.Rewrite(itemID: item.id, tone: tone)
        if item.text.count > Self.maxToneRewriteCharacters {
            request.failed = true
            request.isDone = true
            request.failureText = ClipboardPopupView.rewriteTooLong
            model.rewrite = request
            announce(ClipboardPopupView.rewriteTooLong)
            return
        }
        model.rewrite = request
        announce("Rewriting, \(tone.displayTitle)")
        rewriteTask = Task { [weak self] in
            // Cancelling ends the stream without an error, so every step checks
            // that this request is still the one shown.
            @MainActor func isCurrent(_ self: ClipboardPopupController?) -> Bool {
                !Task.isCancelled && self?.model.rewrite?.id == request.id
            }
            do {
                let stream = MLXClient.shared.streamRephrase(text: item.text, tone: tone,
                                                             language: LanguagePreferences.shared.writingCode)
                for try await token in stream {
                    guard isCurrent(self) else { return }
                    self?.model.rewrite?.text += token
                }
                guard let self, isCurrent(self) else { return }
                let text = SuggestionsViewModel.sanitizedGeneratedText(self.model.rewrite?.text ?? "")
                self.model.rewrite?.text = text
                self.model.rewrite?.failed = text.isEmpty
                self.model.rewrite?.isDone = true
                self.announce(text.isEmpty ? ClipboardPopupView.rewriteFailed
                              : "Ready: \(text.prefix(300)). Return pastes it, Escape goes back.")
            } catch {
                guard let self, isCurrent(self) else { return }
                self.model.rewrite?.failed = true
                self.model.rewrite?.isDone = true
                self.announce(ClipboardPopupView.rewriteFailed)
            }
        }
    }

    private func cancelRewrite() {
        rewriteTask?.cancel()
        rewriteTask = nil
        model.rewrite = nil
        model.confirmingDeleteID = nil
    }

    /// A rewrite is pasted like Writing's: put on the clipboard for the paste,
    /// then your clipboard is put back (it's not a copy of yours).
    private func pasteRewrite(_ text: String) {
        let copyOnly = self.copyOnly || NSWorkspace.shared.frontmostApplication?.processIdentifier != targetPID
        hide(byKey: true)
        if copyOnly {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            showCopied()
            return
        }
        let targetPID = self.targetPID
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            AccessibilityService.shared.pasteViaClipboard(text: text, targetPID: targetPID)
        }
    }

    /// Next to the caret when the app exposes it (on any display), else
    /// upper-middle of the screen with the pointer.
    private func origin() -> CGPoint {
        if !NSApp.isActive, let caret = AccessibilityService.shared.caretScreenRect(),
           let screen = NSScreen.screens.first(where: { $0.frame.intersects(caret) }) {
            return FloatingPanelController.panelOrigin(caretRect: caret, panelSize: Self.size, visibleFrame: screen.visibleFrame)
        }
        let mouse = NSEvent.mouseLocation
        let frame = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        return CGPoint(x: frame.midX - Self.size.width / 2, y: frame.minY + (frame.height - Self.size.height) * 0.65)
    }

    // MARK: - VoiceOver (the panel isn't focused, so it speaks up itself)

    private func announce(_ text: String) {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text,
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    private func announceSelection() {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        let results = model.results
        guard let selection = model.selection(in: results), results.indices.contains(selection) else {
            announce(results.isEmpty ? (model.query.isEmpty ? "No copies yet" : "No matches") : "Selected copy is no longer available")
            return
        }
        announce("\(selection + 1) of \(results.count), \(ClipboardPopupView.spoken(results[selection]))")
    }

    func syncAppearance(_ appearance: NSAppearance?) {
        panel?.appearance = appearance
    }

    private func makePanelIfNeeded() -> KeyablePanel {
        if let panel { return panel }
        let panel = KeyablePanel(contentRect: NSRect(origin: .zero, size: Self.size),
                                 styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.appearance = MainWindowModel.shared.appearance.nsAppearance
        panel.contentView = FirstMouseHostingView(rootView: ClipboardPopupView(model: model) { [weak self] item in
            self?.paste(item)
        })
        self.panel = panel
        return panel
    }

    /// The shortcut as the key tap sees it (Carbon modifiers → CG flags).
    nonisolated static func matches(_ combo: KeyCombo, keyCode: Int64, flags: CGEventFlags) -> Bool {
        ShortcutStore.matchesRegisteredShortcut(combo, keyCode: keyCode, flags: flags)
    }
}
