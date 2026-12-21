import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Model for the floating Prompts popup.
@Observable
@MainActor
public final class PromptsPopupModel {
    var query = "" {
        didSet {
            selection = 0
            rewrite = nil
            confirmingDeleteID = nil
        }
    }
    var selection = 0 {
        didSet {
            if selection != oldValue {
                rewrite = nil
                confirmingDeleteID = nil
            }
        }
    }
    typealias Rewrite = PopupToneRewrite
    var rewrite: Rewrite?
    var confirmingDeleteID: UUID? = nil
    var openCount = 0
    @ObservationIgnored var source: @MainActor () -> [SavedPrompt] = { PromptStore.shared.prompts }

    var results: [SavedPrompt] {
        PromptStore.filter(source(), query: query)
    }

    func move(_ delta: Int) {
        let count = results.count
        guard count > 0 else { return }
        selection = min(max(0, selection + delta), count - 1)
    }
}

/// Non-activating Prompts popup controller. Like `ClipboardPopupController`,
/// the host app below keeps caret focus while a session `KeyConsumerTap` owns
/// the keyboard: type to search, `↑↓` (`⌃N`/`⌃P`) to select, `Return` to paste
/// at the caret (`⌥Return` copies only), `⌘1–9` to quick-paste, `⌘P` to pin,
/// `⌥1–4` to rephrase the prompt in a tone via the local model, `⌥⌫` to delete,
/// and `Esc` to close.
@MainActor
public final class PromptsPopupController {
    public static let shared = PromptsPopupController()
    public static let size = CGSize(width: 440, height: 420)

    public typealias KeyAction = PopupListKeyAction

    nonisolated static func pasteTargetPID(
        copyOnly: Bool,
        targetPID: pid_t?,
        frontmostPID: pid_t?
    ) -> pid_t? {
        guard !copyOnly, let targetPID, frontmostPID == targetPID else { return nil }
        return targetPID
    }

    public typealias LetterKeys = PopupLetterKeys

    nonisolated public static func keyAction(
        keyCode: Int64,
        flags: CGEventFlags,
        characters: String,
        letters: LetterKeys = LetterKeys()
    ) -> KeyAction {
        PopupPanelHost.keyAction(keyCode: keyCode, flags: flags, characters: characters,
                                 letters: letters, shiftPastesPlain: false)
    }

    let model = PromptsPopupModel()
    public private(set) var isPresented = false
    private var copyOnly = false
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

    public func toggle() {
        isPresented ? hide() : show()
    }

    public func show() {
        guard PromptStore.shared.isEnabled, !isPresented else { return }
        targetPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        letters = .current()
        model.query = ""
        model.selection = 0
        model.openCount += 1
        copyOnly = NSApp.isActive
        isPresented = true
        let content = FirstMouseHostingView(rootView: PromptsPopupView(model: model) { [weak self] item in
            self?.paste(item)
        })
        host.present(content: content, at: origin(), copyOnly: copyOnly)
        announce(model.results.isEmpty ? "Snippets, empty."
                 : "Snippets, \(model.results.count) items. Type to search, arrows to choose, Return to paste.")
    }

    /// `byKey`: closed by a key that's still held, so keep swallowing its
    /// repeats until release (else they type into the app below).
    public func hide(byKey: Bool = false, passingKeyThrough: Bool = false) {
        guard isPresented else { return }
        isPresented = false
        InfoTooltipPanel.shared.dismissAll()
        cancelRewrite()
        host.dismiss(byKey: byKey, passingKeyThrough: passingKeyThrough)
    }

    private func cancelRewrite() {
        rewriteTask?.cancel()
        rewriteTask = nil
        model.rewrite = nil
        model.confirmingDeleteID = nil
    }

    /// Next to the caret when the app exposes it, else the middle of the screen.
    private func origin() -> CGPoint {
        let caret = AccessibilityService.shared.getCaretContext()
        let screen = NSScreen.screens.first { $0.frame.intersects(caret.screenRect) }
            ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
            ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return .zero }
        return FloatingPanelController.hasValidCaretOrigin(caret.screenRect)
            ? FloatingPanelController.panelOrigin(caretRect: caret.screenRect, panelSize: Self.size, visibleFrame: visible)
            : CGPoint(x: visible.midX - Self.size.width / 2, y: visible.midY - Self.size.height / 2)
    }

    private func handle(keyCode: Int64, flags: CGEventFlags, characters: String, isRepeat: Bool) -> Bool {
        // The global keyDown monitor never sees swallowed keys, so tell the
        // Right ⌥/⌘ gestures a key went by (else ⌥⌫ twice reads as a double-tap).
        HotkeyManager.shared.interruptGestures()
        let shortcuts = ShortcutStore.shared
        if shortcuts.matchesRegisteredPopupShortcut(.prompts, keyCode: keyCode, flags: flags) {
            if !isRepeat { hide(byKey: true) }
            return true
        }
        if shortcuts.matchesOtherPopupShortcut(keyCode: keyCode, flags: flags, excluding: .prompts) {
            hide(passingKeyThrough: true)
            return false
        }
        let action = Self.keyAction(keyCode: keyCode, flags: flags, characters: characters, letters: letters)
        // A held key never closes, pastes or backs out twice. The tap is only
        // released by hide(byKey:), so the popup keeps the keyboard while it is up.
        if isRepeat {
            switch action {
            case .close, .paste, .copyOnly, .quickPaste: return true
            default: break
            }
        }
        let results = model.results
        switch action {
        case .close:
            // Esc backs out of an active delete confirmation or rewrite first; the next Esc closes the popup.
            if model.confirmingDeleteID != nil {
                model.confirmingDeleteID = nil
                announce("Cancelled delete")
            } else if model.rewrite != nil {
                cancelRewrite()
            } else {
                hide(byKey: true)
            }
        case .paste, .pastePlain:
            if results.indices.contains(model.selection) {
                paste(results[model.selection])
            } else {
                hide(byKey: true)
            }
        case .copyOnly:
            if results.indices.contains(model.selection) {
                copy(results[model.selection])
            } else {
                hide(byKey: true)
            }
        case .quickPaste(let n):
            if results.indices.contains(n - 1) {
                paste(results[n - 1])
            }
        case .togglePin:
            if !isRepeat, results.indices.contains(model.selection) {
                cancelRewrite()
                let id = results[model.selection].id
                let store = PromptStore.shared
                let saved = store.togglePin(id: id)
                model.selection = model.results.firstIndex { $0.id == id } ?? 0
                if saved {
                    let action = store.prompts.first { $0.id == id }?.isPinned == true ? "Pinned" : "Unpinned"
                    announce(store.persistenceWarning.map { "\(action). \($0)" } ?? action)
                } else {
                    announce(store.persistenceError ?? PromptStore.saveFailureMessage)
                }
            }
        case .rewrite(let n):
            let tones = TonePreset.allCases
            if !isRepeat, tones.indices.contains(n - 1), results.indices.contains(model.selection) {
                startRewrite(results[model.selection], tone: tones[n - 1])
            }
        case .up:
            model.move(-1)
            announceSelection()
        case .down:
            model.move(1)
            announceSelection()
        case .deleteBackward:
            if !model.query.isEmpty {
                model.query.removeLast()
                announceSelection()
            }
        case .deleteItem:
            if !isRepeat, results.indices.contains(model.selection) {
                let target = results[model.selection]
                if model.confirmingDeleteID == target.id {
                    confirmDelete(id: target.id)
                } else {
                    model.confirmingDeleteID = target.id
                    announce("Press Option Delete again to delete \(target.title), or Escape to cancel.")
                }
            }
        case .type(let chars):
            model.query.append(chars)
            announceSelection()
        case .ignore:
            break
        case .passThrough:
            hide()
            return false
        }
        return true
    }

    /// The second step of a delete, from ⌥⌫ or the row's Delete button: keeps a
    /// row selected afterwards and says which.
    func confirmDelete(id: UUID) {
        cancelRewrite()
        let store = PromptStore.shared
        guard store.delete(id: id) else {
            announce(store.persistenceError ?? PromptStore.saveFailureMessage)
            return
        }
        model.selection = max(0, min(model.selection, model.results.count - 1))
        if let warning = store.persistenceWarning {
            announce(warning)
        } else {
            announceSelection()
        }
    }

    private func paste(_ prompt: SavedPrompt) {
        if let rewrite = model.rewrite, rewrite.itemID == prompt.id, !rewrite.isDone {
            return
        }
        let overrideText = (model.rewrite?.itemID == prompt.id && model.rewrite?.isDone == true && model.rewrite?.failed == false)
            ? model.rewrite?.text : nil
        let intendedPID = Self.pasteTargetPID(
            copyOnly: copyOnly,
            targetPID: targetPID,
            frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier
        )
        hide(byKey: true)
        let copyPrompt = {
            PromptStore.shared.copyToClipboard(prompt, textOverride: overrideText)
            FeedbackPill.shared.show("Copied snippet", symbol: "doc.on.doc.fill", tint: UI.promptsAccent)
        }
        guard let intendedPID else { copyPrompt(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + PopupPanelHost.closeBeforePaste) {
            guard let targetPID = Self.pasteTargetPID(
                copyOnly: false,
                targetPID: intendedPID,
                frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier
            ) else { copyPrompt(); return }
            PromptStore.shared.pasteAtCaret(prompt, textOverride: overrideText, targetPID: targetPID)
        }
    }

    private func copy(_ prompt: SavedPrompt) {
        if let rewrite = model.rewrite, rewrite.itemID == prompt.id, !rewrite.isDone {
            return
        }
        let overrideText = (model.rewrite?.itemID == prompt.id && model.rewrite?.isDone == true && model.rewrite?.failed == false)
            ? model.rewrite?.text : nil
        hide(byKey: true)
        PromptStore.shared.copyToClipboard(prompt, textOverride: overrideText)
        FeedbackPill.shared.show("Copied snippet", symbol: "doc.on.doc.fill", tint: UI.promptsAccent)
    }

    private func startRewrite(_ prompt: SavedPrompt, tone: TonePreset) {
        rewriteTask?.cancel()
        // The same tone again on a finished rewrite puts the original back.
        if model.rewrite?.itemID == prompt.id, model.rewrite?.tone == tone, model.rewrite?.isDone == true {
            model.rewrite = nil
            return
        }
        rewriteTask = PopupToneRewrite.run(itemID: prompt.id, text: prompt.content, tone: tone,
                                           read: { [weak self] in self?.model.rewrite },
                                           write: { [weak self] in self?.model.rewrite = $0 })
    }

    private func announce(_ text: String) {
        PopupPanelHost.announce(text)
    }

    private func announceSelection() {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        let results = model.results
        guard results.indices.contains(model.selection) else {
            announce(model.query.isEmpty ? "No snippets yet" : "No matches")
            return
        }
        announce("\(model.selection + 1) of \(results.count), \(PromptsPopupView.spoken(results[model.selection]))")
    }

    public func syncAppearance(_ appearance: NSAppearance?) {
        host.syncAppearance(appearance)
    }
}
