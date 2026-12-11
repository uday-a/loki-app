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
    struct Rewrite: Equatable {
        let id = UUID()
        let promptID: UUID
        let tone: TonePreset
        var text = ""
        var isDone = false
        var failed = false
        /// Shown instead of the engine message (too long to rewrite).
        var failureText: String? = nil
    }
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

    public enum KeyAction: Equatable {
        case close, paste, copyOnly, togglePin, up, down, deleteBackward, deleteItem
        case quickPaste(Int)
        case rewrite(Int)
        case type(String)
        case ignore
        case passThrough
    }

    nonisolated static func pasteTargetPID(
        copyOnly: Bool,
        targetPID: pid_t?,
        frontmostPID: pid_t?
    ) -> pid_t? {
        guard !copyOnly, let targetPID, frontmostPID == targetPID else { return nil }
        return targetPID
    }

    nonisolated private static let digitKeyCodes: [Int64] = [18, 19, 20, 21, 23, 22, 26, 28, 25]

    public struct LetterKeys: Equatable, Sendable {
        public var p: Int64 = 35
        public var n: Int64 = 45
        public init(p: Int64 = 35, n: Int64 = 45) {
            self.p = p
            self.n = n
        }
    }

    nonisolated public static func keyAction(
        keyCode: Int64,
        flags: CGEventFlags,
        characters: String,
        letters: LetterKeys = LetterKeys()
    ) -> KeyAction {
        let command = flags.contains(.maskCommand)
        let control = flags.contains(.maskControl)
        let option = flags.contains(.maskAlternate)
        switch keyCode {
        case 53: return .close
        case 36, 76:
            return option ? .copyOnly : .paste
        case 126: return .up
        case 125: return .down
        case 51: return option || command ? .deleteItem : .deleteBackward
        default: break
        }
        if control {
            switch keyCode {
            case letters.n: return .down
            case letters.p: return .up
            default: return .passThrough
            }
        }
        if command {
            if let index = digitKeyCodes.firstIndex(of: keyCode) { return .quickPaste(index + 1) }
            if keyCode == letters.p { return .togglePin }
            return .passThrough
        }
        if option, let index = digitKeyCodes.prefix(4).firstIndex(of: keyCode) { return .rewrite(index + 1) }
        if !characters.isEmpty, !characters.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            return .type(characters)
        }
        return .ignore
    }

    let model = PromptsPopupModel()
    private var panel: KeyablePanel?
    private var monitors: [Any] = []
    public private(set) var isPresented = false
    private var copyOnly = false
    private var targetPID: pid_t?
    private var rewriteTask: Task<Void, Never>?
    private var letters = LetterKeys()

    private lazy var keyTap = KeyConsumerTap { [weak self] keyCode, flags, characters, isRepeat in
        self?.handle(keyCode: keyCode, flags: flags, characters: characters, isRepeat: isRepeat) ?? false
    }

    private init() {}

    public func toggle() {
        isPresented ? hide() : show()
    }

    public func show() {
        guard PromptStore.shared.isEnabled, !isPresented else { return }
        let panel = makePanelIfNeeded()
        targetPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        letters = LetterKeys(
            p: Int64(KeyboardLayout.keyCode(for: "p", ansi: 35)),
            n: Int64(KeyboardLayout.keyCode(for: "n", ansi: 45))
        )
        model.query = ""
        model.selection = 0
        model.openCount += 1
        position(panel)
        let targetFrame = panel.frame
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if reduceMotion {
            panel.alphaValue = 1
        } else {
            panel.alphaValue = 0
            panel.setFrame(NSRect(origin: CGPoint(x: targetFrame.origin.x, y: targetFrame.origin.y - 4), size: targetFrame.size), display: true)
        }
        isPresented = true

        copyOnly = NSApp.isActive
        keyTap.start()
        let tapInstalled = keyTap.isActive && !IsSecureEventInputEnabled() && !copyOnly
        if tapInstalled {
            panel.orderFrontRegardless()
        } else {
            keyTap.stop()
            panel.allowsKeyWindow = true
            panel.makeKeyAndOrderFront(nil)
        }
        if !reduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = UI.Motion.keyboardEnter
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
                panel.animator().setFrame(targetFrame, display: true)
            }
        }
        installMonitors(withLocalKeys: !tapInstalled)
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
        if passingKeyThrough {
            keyTap.stopWhenReleased(passingActiveKeyThrough: true)
        } else {
            byKey ? keyTap.stopWhenReleased() : keyTap.stop()
        }
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors.removeAll()
        panel?.allowsKeyWindow = false
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    private func cancelRewrite() {
        rewriteTask?.cancel()
        rewriteTask = nil
        model.rewrite = nil
        model.confirmingDeleteID = nil
    }

    private func position(_ panel: NSPanel) {
        let caret = AccessibilityService.shared.getCaretContext()
        let screen = NSScreen.screens.first { $0.frame.intersects(caret.screenRect) }
            ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
            ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }
        let origin: CGPoint = FloatingPanelController.hasValidCaretOrigin(caret.screenRect)
            ? FloatingPanelController.panelOrigin(caretRect: caret.screenRect, panelSize: Self.size, visibleFrame: visible)
            : CGPoint(x: visible.midX - Self.size.width / 2, y: visible.midY - Self.size.height / 2)
        panel.setFrame(NSRect(origin: origin, size: Self.size), display: true)
    }

    private func installMonitors(withLocalKeys: Bool) {
        let outsideMouse: (NSEvent) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel, !panel.frame.contains(NSEvent.mouseLocation) else { return }
                self.hide()
            }
        }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: outsideMouse) {
            monitors.append(m)
        }
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { event in
            outsideMouse(event)
            return event
        }) {
            monitors.append(m)
        }
        if withLocalKeys, let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            let flags = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
            let handled = MainActor.assumeIsolated {
                self?.handle(
                    keyCode: Int64(event.keyCode),
                    flags: flags,
                    characters: event.characters ?? "",
                    isRepeat: event.isARepeat
                ) ?? false
            }
            return handled ? nil : event
        }) {
            monitors.append(m)
        }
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
        case .paste:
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
        if let rewrite = model.rewrite, rewrite.promptID == prompt.id, !rewrite.isDone {
            return
        }
        let overrideText = (model.rewrite?.promptID == prompt.id && model.rewrite?.isDone == true && model.rewrite?.failed == false)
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
            guard let targetPID = Self.pasteTargetPID(
                copyOnly: false,
                targetPID: intendedPID,
                frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier
            ) else { copyPrompt(); return }
            PromptStore.shared.pasteAtCaret(prompt, textOverride: overrideText, targetPID: targetPID)
        }
    }

    private func copy(_ prompt: SavedPrompt) {
        if let rewrite = model.rewrite, rewrite.promptID == prompt.id, !rewrite.isDone {
            return
        }
        let overrideText = (model.rewrite?.promptID == prompt.id && model.rewrite?.isDone == true && model.rewrite?.failed == false)
            ? model.rewrite?.text : nil
        hide(byKey: true)
        PromptStore.shared.copyToClipboard(prompt, textOverride: overrideText)
        FeedbackPill.shared.show("Copied snippet", symbol: "doc.on.doc.fill", tint: UI.promptsAccent)
    }

    private func startRewrite(_ prompt: SavedPrompt, tone: TonePreset) {
        rewriteTask?.cancel()
        if model.rewrite?.promptID == prompt.id, model.rewrite?.tone == tone, model.rewrite?.isDone == true {
            model.rewrite = nil
            return
        }
        var state = PromptsPopupModel.Rewrite(promptID: prompt.id, tone: tone)
        let requestID = state.id
        // Same limit as the clipboard popup: a long template would come back cut off.
        if prompt.content.count > ClipboardPopupController.maxToneRewriteCharacters {
            state.failed = true
            state.isDone = true
            state.failureText = ClipboardPopupView.rewriteTooLong
            model.rewrite = state
            announce(ClipboardPopupView.rewriteTooLong)
            return
        }
        model.rewrite = state
        announce("Rewriting, \(tone.displayTitle)")
        let text = prompt.content
        let lang = LanguagePreferences.shared.writingCode
        rewriteTask = Task { [weak self] in
            var full = ""
            do {
                for try await token in MLXClient.shared.streamRephrase(text: text, tone: tone, language: lang) {
                    guard !Task.isCancelled, let self, self.model.rewrite?.id == requestID else { return }
                    full += token
                    self.model.rewrite?.text = full
                }
                guard let self, self.model.rewrite?.id == requestID else { return }
                let clean = SuggestionsViewModel.sanitizedGeneratedText(full)
                self.model.rewrite?.text = clean
                self.model.rewrite?.failed = clean.isEmpty
                self.model.rewrite?.isDone = true
                self.announce(clean.isEmpty ? PromptsPopupView.rewriteFailed
                              : "Ready: \(clean.prefix(300)). Return pastes it, Escape goes back.")
            } catch {
                guard !Task.isCancelled, let self, self.model.rewrite?.id == requestID else { return }
                self.model.rewrite?.failed = true
                self.model.rewrite?.isDone = true
                self.announce(PromptsPopupView.rewriteFailed)
            }
        }
    }

    private func announce(_ text: String) {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text,
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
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
        panel?.appearance = appearance
    }

    private func makePanelIfNeeded() -> KeyablePanel {
        if let panel { return panel }
        let panel = KeyablePanel(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.appearance = MainWindowModel.shared.appearance.nsAppearance
        panel.contentView = FirstMouseHostingView(rootView: PromptsPopupView(model: model) { [weak self] item in
            self?.paste(item)
        })
        self.panel = panel
        return panel
    }
}
