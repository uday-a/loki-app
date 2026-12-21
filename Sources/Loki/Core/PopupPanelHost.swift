import AppKit
import Carbon.HIToolbox

/// What a key means in a list popup (clipboard history, snippets).
public enum PopupListKeyAction: Equatable {
    case close, paste, pastePlain, copyOnly, togglePin, up, down, deleteBackward, deleteItem
    case quickPaste(Int)          // 1…9
    case rewrite(Int)             // ⌥1…⌥4: tone 1…4
    case type(String)
    case ignore                   // consumed, does nothing (Tab, ←→, F-keys)
    case passThrough              // closes the popup and lets the key through (⌘Tab, ⌘Space…)
}

/// Key codes of the letters used with ⌘/⌃ (P, N), for the current layout:
/// on Dvorak or Colemak, P isn't ANSI key 35.
public struct PopupLetterKeys: Equatable, Sendable {
    public var p: Int64 = 35
    public var n: Int64 = 45
    public init(p: Int64 = 35, n: Int64 = 45) {
        self.p = p
        self.n = n
    }

    @MainActor static func current() -> PopupLetterKeys {
        PopupLetterKeys(p: Int64(KeyboardLayout.keyCode(for: "p", ansi: 35)),
                        n: Int64(KeyboardLayout.keyCode(for: "n", ansi: 45)))
    }
}

/// The window side of a list popup: a panel that never takes focus, a key tap
/// that owns the keyboard while it is up, outside-click dismissal, the
/// entrance motion and VoiceOver announcements. What the keys do, and what is
/// listed, stays with each popup's own controller.
@MainActor
final class PopupPanelHost {
    /// Digit row key codes for ⌘1…⌘9 (ANSI: 1 2 3 4 5 6 7 8 9).
    nonisolated private static let digitKeyCodes: [Int64] = [18, 19, 20, 21, 23, 22, 26, 28, 25]

    /// The popup's keys. A pure function so the rules are testable.
    /// `shiftPastesPlain`: ⇧Return is a plain-text paste (clipboard only).
    nonisolated static func keyAction(keyCode: Int64, flags: CGEventFlags, characters: String,
                                      letters: PopupLetterKeys, shiftPastesPlain: Bool) -> PopupListKeyAction {
        let command = flags.contains(.maskCommand), control = flags.contains(.maskControl)
        let option = flags.contains(.maskAlternate)
        switch keyCode {
        case 53: return .close                                    // Esc
        case 36, 76:                                              // Return, keypad Enter
            if option { return .copyOnly }                        // ⌥ copies only
            return shiftPastesPlain && flags.contains(.maskShift) ? .pastePlain : .paste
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

    /// How long a paste waits after the panel closes, so ⌘V lands in the app
    /// below. macOS gives no callback for the panel leaving the screen.
    static let closeBeforePaste: TimeInterval = 0.05

    /// The panel isn't focused, so it speaks up itself.
    static func announce(_ text: String) {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text,
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    private let size: CGSize
    private let handleKey: (_ keyCode: Int64, _ flags: CGEventFlags, _ characters: String, _ isRepeat: Bool) -> Bool
    private let onOutsideClick: () -> Void
    private(set) var panel: KeyablePanel?
    private var monitors: [Any] = []

    private lazy var keyTap = KeyConsumerTap { [weak self] keyCode, flags, characters, isRepeat in
        self?.handleKey(keyCode, flags, characters, isRepeat) ?? false
    }

    /// `handleKey` gets one key from the tap or the local monitor and returns
    /// true when it's the popup's.
    init(size: CGSize,
         handleKey: @escaping (_ keyCode: Int64, _ flags: CGEventFlags, _ characters: String, _ isRepeat: Bool) -> Bool,
         onOutsideClick: @escaping () -> Void) {
        self.size = size
        self.handleKey = handleKey
        self.onOutsideClick = onOutsideClick
    }

    /// `copyOnly`: opened from Loki's own window, so there's no app below to
    /// keep focus for.
    func present(content: NSView, at origin: CGPoint, copyOnly: Bool) {
        let panel = KeyablePanel.floating(size: size)
        panel.appearance = MainWindowModel.shared.appearance.nsAppearance
        panel.contentView = content
        self.panel = panel

        let targetFrame = NSRect(origin: origin, size: size)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if reduceMotion {
            panel.alphaValue = 1
            panel.setFrame(targetFrame, display: true)
        } else {
            panel.alphaValue = 0
            panel.setFrame(NSRect(origin: CGPoint(x: origin.x, y: origin.y - 4), size: size), display: true)
        }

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
                let handled = MainActor.assumeIsolated {
                    self?.handleKey(Int64(event.keyCode), flags, event.characters ?? "", event.isARepeat) ?? false
                }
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
        // A global monitor never fires for clicks in Loki's own windows, so both.
        let mouseDown: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let localClick = NSEvent.addLocalMonitorForEvents(matching: mouseDown, handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel else { return }
                if event.window !== panel && !panel.frame.contains(NSEvent.mouseLocation) {
                    self.onOutsideClick()
                }
            }
            return event
        }) { monitors.append(localClick) }
        if let globalClick = NSEvent.addGlobalMonitorForEvents(matching: mouseDown, handler: { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let frame = self.panel?.frame, !frame.contains(NSEvent.mouseLocation) else { return }
                self.onOutsideClick()
            }
        }) { monitors.append(globalClick) }
    }

    /// `byKey`: closed by a key that's still held, so keep swallowing its
    /// repeats until it's released (else they type into the app below).
    func dismiss(byKey: Bool, passingKeyThrough: Bool) {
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

    func syncAppearance(_ appearance: NSAppearance?) {
        panel?.appearance = appearance
    }
}
