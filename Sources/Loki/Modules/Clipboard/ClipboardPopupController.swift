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
    typealias Rewrite = PopupToneRewrite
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

    typealias KeyAction = PopupListKeyAction
    typealias LetterKeys = PopupLetterKeys

    /// The popup's keys (⇧Return pastes as plain text here).
    nonisolated static func keyAction(keyCode: Int64, flags: CGEventFlags, characters: String,
                                      letters: LetterKeys = LetterKeys()) -> KeyAction {
        PopupPanelHost.keyAction(keyCode: keyCode, flags: flags, characters: characters,
                                 letters: letters, shiftPastesPlain: true)
    }

    let model = ClipboardPopupModel()
    private(set) var isPresented = false
    /// Opened from Loki's own window: there's no app below to paste into.
    private var copyOnly = false
    /// The app the popup opened over: a paste only ever goes there.
    private var targetPID: pid_t?
    private var rewriteTask: Task<Void, Never>?
    private var letters = LetterKeys()

    private lazy var host = PopupPanelHost(
        size: Self.size,
        handleKey: { [weak self] keyCode, flags, characters, isRepeat in
            self?.handle(keyCode: keyCode, flags: flags, characters: characters, isRepeat: isRepeat) ?? false
        },
        onOutsideClick: { [weak self] in self?.hide() }
    )

    /// Nil while hidden: the panel and its views are released on hide.
    var panel: NSPanel? { host.panel }

    private init() {}

    func toggle() {
        isPresented ? hide() : show()
    }

    func show() {
        guard ClipboardService.shared.isEnabled, !isPresented else { return }
        ClipboardService.shared.pollNow()             // your latest copy is listed
        targetPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        letters = .current()
        model.query = ""
        model.openCount += 1
        copyOnly = NSApp.isActive
        model.copyOnly = copyOnly
        isPresented = true
        let content = FirstMouseHostingView(rootView: ClipboardPopupView(model: model) { [weak self] item in
            self?.paste(item)
        })
        host.present(content: content, at: origin(), copyOnly: copyOnly)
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
        host.dismiss(byKey: byKey, passingKeyThrough: passingKeyThrough)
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
        DispatchQueue.main.asyncAfter(deadline: .now() + PopupPanelHost.closeBeforePaste) {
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

    static let maxToneRewriteCharacters = PopupToneRewrite.maxCharacters

    private func startRewrite(tone: TonePreset, item: ClipboardItem) {
        guard item.kind == .text || item.kind == .richText else {
            announce(ClipboardPopupView.rewriteTextOnly)
            return
        }
        cancelRewrite()
        rewriteTask = PopupToneRewrite.run(itemID: item.id, text: item.text, tone: tone,
                                           read: { [weak self] in self?.model.rewrite },
                                           write: { [weak self] in self?.model.rewrite = $0 })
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
        DispatchQueue.main.asyncAfter(deadline: .now() + PopupPanelHost.closeBeforePaste) {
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
        PopupPanelHost.announce(text)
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
        host.syncAppearance(appearance)
    }

    /// The shortcut as the key tap sees it (Carbon modifiers → CG flags).
    nonisolated static func matches(_ combo: KeyCombo, keyCode: Int64, flags: CGEventFlags) -> Bool {
        ShortcutStore.matchesRegisteredShortcut(combo, keyCode: keyCode, flags: flags)
    }
}
