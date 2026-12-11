import AppKit
import Carbon
import Foundation
import os

/// A global key combination: Carbon key code + Carbon modifier mask, plus the
/// key's printable label captured when it was recorded.
public struct KeyCombo: Codable, Equatable, Sendable {
    public var keyCode: UInt32
    public var modifiers: UInt32
    public var key: String

    public init(keyCode: UInt32, modifiers: UInt32, key: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.key = key
    }

    /// "⌃⌥⇧⌘" order, as macOS menus show it.
    public var display: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + key
    }

    /// Carbon modifier mask from AppKit flags (⌃⌥⇧⌘ only).
    public static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if flags.contains(.control) { m |= UInt32(controlKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        return m
    }

    /// Printable label for a key code (special keys get their symbol).
    public static func label(keyCode: UInt16, characters: String?) -> String {
        let special: [UInt16: String] = [49: "Space", 36: "↩", 48: "⇥", 51: "⌫", 53: "⎋", 123: "←", 124: "→",
                                         125: "↓", 126: "↑", 122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5",
                                         97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12"]
        if let s = special[keyCode] { return s }
        return (characters ?? "?").uppercased()
    }

    /// A global shortcut needs ⌘, ⌥ or ⌃ (or is a function key), so plain
    /// typing can never trigger it.
    public var isValidGlobalShortcut: Bool {
        let strong = UInt32(cmdKey) | UInt32(optionKey) | UInt32(controlKey)
        let functionKeys: Set<UInt32> = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
        return modifiers & strong != 0 || functionKeys.contains(keyCode)
    }
}

/// Selectable lone-modifier trigger key for Writing (tap for suggestions,
/// double-tap for quick fix) and Voice (hold to talk, double-tap for hands-free).
public enum ModifierTriggerKey: String, CaseIterable, Identifiable, Codable, Sendable {
    case rightOption = "rightOption"
    case rightCommand = "rightCommand"
    case leftOption = "leftOption"
    case rightShift = "rightShift"
    case rightControl = "rightControl"
    case fn = "fn"
    case off = "off"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .rightOption: return "Right ⌥"
        case .rightCommand: return "Right ⌘"
        case .leftOption: return "Left ⌥"
        case .rightShift: return "Right ⇧"
        case .rightControl: return "Right ⌃"
        case .fn: return "Fn (Globe)"
        case .off: return "Off"
        }
    }

    public var keyCode: UInt16 {
        switch self {
        case .rightOption: return 61
        case .rightCommand: return 54
        case .leftOption: return 58
        case .rightShift: return 60
        case .rightControl: return 62
        case .fn: return 63
        case .off: return 0
        }
    }

    public var deviceBit: UInt {
        switch self {
        case .rightOption: return 0x40
        case .rightCommand: return 0x10
        case .leftOption: return 0x20
        case .rightShift: return 0x04
        case .rightControl: return 0x2000
        case .fn: return 0x800000
        case .off: return 0
        }
    }

    public var cgMask: CGEventFlags {
        switch self {
        case .rightOption, .leftOption: return .maskAlternate
        case .rightCommand: return .maskCommand
        case .rightShift: return .maskShift
        case .rightControl: return .maskControl
        case .fn: return .maskSecondaryFn
        case .off: return []
        }
    }
}

/// The app's global shortcuts: defaults plus any the user recorded or unset.
public enum ShortcutAction: String, CaseIterable, Identifiable, Sendable {
    case rewrite, rewriteAlt, rephraseCard, suggestions, quickFix, dictation, clipboard, keepAwake, windowPicker, prompts, expandSnippet

    public var id: String { rawValue }

    /// Primary actions shown in the Shortcuts UI (retires redundant duplicate
    /// `.rewriteAlt` and `.rephraseCard` rows while keeping them for legacy tests).
    public static var primaryActions: [ShortcutAction] {
        [.rewrite, .suggestions, .quickFix, .dictation, .clipboard, .keepAwake, .windowPicker, .prompts, .expandSnippet]
    }

    /// Clipboard History (`⌥V`), Window Layout Picker (`⌥W`), and Saved Prompts (`⌥P`) are enabled by default;
    /// all other global shortcuts start unset (`"Not set"`) so users can opt in to whichever ones they want.
    public var isUnsetByDefault: Bool {
        self != .clipboard && self != .windowPicker && self != .prompts && self != .expandSnippet
    }

    public var title: String {
        switch self {
        case .rewrite: return "Rewrite / open card at caret"
        case .rewriteAlt: return "Rewrite at the caret (alternate)"
        case .rephraseCard: return "Open the rephrase card"
        case .suggestions: return "Show tone suggestions at caret"
        case .quickFix: return "Quick-fix grammar in place"
        case .dictation: return "Start / stop voice dictation"
        case .clipboard: return "Open clipboard history"
        case .keepAwake: return "Turn Keep Awake on or off"
        case .windowPicker: return "Open window layout picker"
        case .prompts: return "Open snippets popup"
        case .expandSnippet: return "Expand the short code before the cursor"
        }
    }

    public var defaultCombo: KeyCombo {
        switch self {
        case .rewrite: return KeyCombo(keyCode: 49, modifiers: UInt32(optionKey), key: "Space")
        case .rewriteAlt: return KeyCombo(keyCode: 42, modifiers: UInt32(optionKey), key: "\\")
        case .rephraseCard: return KeyCombo(keyCode: 5, modifiers: UInt32(cmdKey | shiftKey), key: "G")
        case .suggestions: return KeyCombo(keyCode: 1, modifiers: UInt32(controlKey | optionKey), key: "S")
        case .quickFix: return KeyCombo(keyCode: 15, modifiers: UInt32(controlKey | optionKey), key: "R")
        case .dictation: return KeyCombo(keyCode: 2, modifiers: UInt32(optionKey), key: "D")
        case .clipboard: return KeyCombo(keyCode: 9, modifiers: UInt32(optionKey), key: "V")
        case .keepAwake: return KeyCombo(keyCode: 40, modifiers: UInt32(optionKey), key: "K")
        case .windowPicker: return KeyCombo(keyCode: 13, modifiers: UInt32(optionKey), key: "W")
        case .prompts: return KeyCombo(keyCode: 35, modifiers: UInt32(optionKey), key: "P")
        case .expandSnippet: return KeyCombo(keyCode: 48, modifiers: UInt32(optionKey), key: "Tab")
        }
    }

    /// Carbon hot-key ID; kept equal to the original fixed IDs (4 = dictation).
    var hotKeyID: UInt32 {
        switch self {
        case .rewrite: return 1
        case .rewriteAlt: return 2
        case .rephraseCard: return 3
        case .dictation: return 4
        case .clipboard: return 5
        case .keepAwake: return 6
        case .suggestions: return 7
        case .quickFix: return 8
        case .windowPicker: return 9
        case .prompts: return 10
        case .expandSnippet: return 11
        }
    }
}

@Observable
@MainActor
public final class ShortcutStore {
    public static let shared = ShortcutStore()

    private let defaults: UserDefaults
    private static let rightOptionKey = "shortcut.rightOptionGestures"
    private static let writingGestureKeyName = "shortcut.writingGestureKey"
    private static let voiceGestureKeyName = "shortcut.voiceGestureKey"

    /// Current combo per action (override or default).
    public private(set) var combos: [ShortcutAction: KeyCombo] = [:]
    /// Actions explicitly unset (disabled) by the user.
    public private(set) var unsetActions: Set<ShortcutAction> = []
    /// Actions whose Carbon `RegisterEventHotKey` failed because another app or macOS claimed the shortcut.
    public var registrationFailed: Set<ShortcutAction> = []

    /// The action whose shortcut is being recorded in Settings, if any.
    public var recording: ShortcutAction?
    public var recordingMessage: String?
    public var isConfirmingResetAll: Bool = false

    /// Master switch for lone-modifier gestures (`writingGestureKey` and `voiceGestureKey`).
    public var rightOptionEnabled: Bool {
        didSet {
            defaults.set(rightOptionEnabled, forKey: Self.rightOptionKey)
            HotkeyManager.shared.reload()       // installs or removes the key monitors
        }
    }

    /// Modifier key for Writing (single-tap = tone suggestions, double-tap = quick fix).
    public var writingGestureKey: ModifierTriggerKey {
        didSet {
            defaults.set(writingGestureKey.rawValue, forKey: Self.writingGestureKeyName)
            HotkeyManager.shared.reload()
        }
    }

    /// Modifier key for Voice (hold = push-to-talk, double-tap = hands-free).
    public var voiceGestureKey: ModifierTriggerKey {
        didSet {
            defaults.set(voiceGestureKey.rawValue, forKey: Self.voiceGestureKeyName)
            HotkeyManager.shared.reload()
        }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.rightOptionEnabled = defaults.object(forKey: Self.rightOptionKey) as? Bool ?? true
        self.writingGestureKey = defaults.string(forKey: Self.writingGestureKeyName)
            .flatMap(ModifierTriggerKey.init(rawValue:)) ?? .rightOption
        self.voiceGestureKey = defaults.string(forKey: Self.voiceGestureKeyName)
            .flatMap(ModifierTriggerKey.init(rawValue:)) ?? .rightCommand
        for action in ShortcutAction.allCases {
            let savedCombo = Self.load(action, from: defaults)
            combos[action] = savedCombo ?? action.defaultCombo
            if let explicitUnset = defaults.object(forKey: Self.unsetKey(action)) as? Bool {
                if explicitUnset {
                    unsetActions.insert(action)
                }
            } else if savedCombo == nil && action.isUnsetByDefault {
                unsetActions.insert(action)
            }
        }
    }

    private static func key(_ action: ShortcutAction) -> String { "shortcut.\(action.rawValue)" }
    private static func unsetKey(_ action: ShortcutAction) -> String { "shortcut.unset.\(action.rawValue)" }

    private static func load(_ action: ShortcutAction, from defaults: UserDefaults) -> KeyCombo? {
        defaults.data(forKey: key(action)).flatMap { try? JSONDecoder().decode(KeyCombo.self, from: $0) }
    }

    public func isUnset(_ action: ShortcutAction) -> Bool {
        unsetActions.contains(action)
    }

    public func activeCombo(_ action: ShortcutAction) -> KeyCombo? {
        unsetActions.contains(action) ? nil : combo(action)
    }

    /// Shared exact matcher for a registered popup shortcut. Passing nil for
    /// a disabled, unset, or failed registration leaves its character available.
    nonisolated static func matchesRegisteredShortcut(
        _ combo: KeyCombo?,
        keyCode: Int64,
        flags: CGEventFlags
    ) -> Bool {
        guard let combo, Int64(combo.keyCode) == keyCode else { return false }
        let wanted: [(UInt32, CGEventFlags)] = [
            (UInt32(cmdKey), .maskCommand), (UInt32(optionKey), .maskAlternate),
            (UInt32(controlKey), .maskControl), (UInt32(shiftKey), .maskShift)
        ]
        return wanted.allSatisfy { ((combo.modifiers & $0.0) != 0) == flags.contains($0.1) }
    }

    /// The popup shortcuts currently registered by Loki, including custom
    /// window layouts. Disabled, unset, and failed Carbon registrations are
    /// deliberately excluded so their modifier characters remain available.
    func matchesOtherPopupShortcut(
        keyCode: Int64,
        flags: CGEventFlags,
        excluding action: ShortcutAction
    ) -> Bool {
        for candidate in [ShortcutAction.clipboard, .prompts, .windowPicker] {
            guard let combo = registeredPopupCombo(candidate) else { continue }
            if Self.matchesOtherRegisteredPopupShortcut(
                candidate: candidate,
                combo: combo,
                keyCode: keyCode,
                flags: flags,
                excluding: action
            ) { return true }
        }

        let windows = WindowSnapService.shared
        for layout in WindowTileLayout.allCases {
            guard !windows.registrationFailed.contains(layout), let combo = windows.activeCombo(layout) else { continue }
            if Self.matchesRegisteredShortcut(combo, keyCode: keyCode, flags: flags) { return true }
        }
        return false
    }

    nonisolated static func matchesOtherRegisteredPopupShortcut(
        candidate: ShortcutAction,
        combo: KeyCombo?,
        keyCode: Int64,
        flags: CGEventFlags,
        excluding action: ShortcutAction
    ) -> Bool {
        candidate != action && matchesRegisteredShortcut(combo, keyCode: keyCode, flags: flags)
    }

    func matchesRegisteredPopupShortcut(
        _ action: ShortcutAction,
        keyCode: Int64,
        flags: CGEventFlags
    ) -> Bool {
        Self.matchesRegisteredShortcut(registeredPopupCombo(action), keyCode: keyCode, flags: flags)
    }

    private func registeredPopupCombo(_ action: ShortcutAction) -> KeyCombo? {
        guard !registrationFailed.contains(action), let combo = activeCombo(action) else { return nil }
        switch action {
        case .clipboard:
            guard ClipboardService.shared.isEnabled else { return nil }
        case .prompts:
            guard PromptStore.shared.isEnabled else { return nil }
        case .windowPicker:
            guard WindowSnapService.shared.isEnabled else { return nil }
        default:
            return nil
        }
        return combo
    }

    public func combo(_ action: ShortcutAction) -> KeyCombo { combos[action] ?? action.defaultCombo }

    public func display(_ action: ShortcutAction) -> String {
        unsetActions.contains(action) ? "Not set" : combo(action).display
    }

    public func isDefault(_ action: ShortcutAction) -> Bool {
        if action.isUnsetByDefault {
            return unsetActions.contains(action)
        }
        return !unsetActions.contains(action) && combo(action) == action.defaultCombo
    }

    /// Which other active Loki action already uses this combo, if any.
    public func conflict(for combo: KeyCombo, excluding action: ShortcutAction) -> ShortcutAction? {
        ShortcutAction.allCases.first {
            $0 != action
                && !unsetActions.contains($0)
                && self.combo($0).keyCode == combo.keyCode
                && self.combo($0).modifiers == combo.modifiers
        }
    }

    /// Warns when a shortcut collides with a standard macOS system shortcut.
    public static func systemConflictWarning(for combo: KeyCombo) -> String? {
        let cmd = UInt32(cmdKey)
        let opt = UInt32(optionKey)
        let shift = UInt32(shiftKey)
        let ctrl = UInt32(controlKey)

        if combo.modifiers == cmd {
            let reserved: [UInt32: String] = [
                0: "Select All (⌘A)", 6: "Undo (⌘Z)", 7: "Cut (⌘X)", 8: "Copy (⌘C)",
                9: "Paste (⌘V)", 12: "Quit (⌘Q)", 13: "Close Window (⌘W)", 49: "Spotlight (⌘Space)",
                48: "App Switcher (⌘⇥)", 4: "Hide App (⌘H)", 46: "Minimize (⌘M)"
            ]
            if let name = reserved[combo.keyCode] {
                return "Conflicts with macOS \(name)"
            }
        }
        if combo.modifiers == (cmd | shift) && combo.keyCode == 5 {
            return "Conflicts with Find Previous / Go to Folder (⇧⌘G)"
        }
        if combo.modifiers == (ctrl | opt) && combo.keyCode == 3 {
            return "Conflicts with macOS Window Fill (⌃⌥F)"
        }
        return nil
    }

    /// Returns a user-facing warning if this shortcut failed Carbon registration
    /// or clashes with another Loki shortcut or a standard macOS shortcut.
    public func warning(for action: ShortcutAction) -> String? {
        guard !isUnset(action) else { return nil }
        if registrationFailed.contains(action) {
            return "Shortcut is already in use by macOS or another running app"
        }
        let current = combo(action)
        if let other = conflict(for: current, excluding: action) {
            return "Clashes with \"\(other.title)\""
        }
        return Self.systemConflictWarning(for: current)
    }

    public func set(_ combo: KeyCombo, for action: ShortcutAction) {
        unsetActions.remove(action)
        if action.isUnsetByDefault {
            defaults.set(false, forKey: Self.unsetKey(action))
        } else {
            defaults.removeObject(forKey: Self.unsetKey(action))
        }
        combos[action] = combo
        if combo == action.defaultCombo {
            defaults.removeObject(forKey: Self.key(action))
        } else if let data = try? JSONEncoder().encode(combo) {
            defaults.set(data, forKey: Self.key(action))
        }
        HotkeyManager.shared.reload()
    }

    /// Unsets (disables) a shortcut so it registers no global hotkey.
    public func clear(_ action: ShortcutAction) {
        unsetActions.insert(action)
        defaults.set(true, forKey: Self.unsetKey(action))
        HotkeyManager.shared.reload()
    }

    public func reset(_ action: ShortcutAction) {
        if action.isUnsetByDefault {
            unsetActions.insert(action)
        } else {
            unsetActions.remove(action)
        }
        defaults.removeObject(forKey: Self.unsetKey(action))
        combos[action] = action.defaultCombo
        defaults.removeObject(forKey: Self.key(action))
        HotkeyManager.shared.reload()
    }

    public func resetAll() {
        for action in ShortcutAction.allCases {
            reset(action)
        }
        rightOptionEnabled = true
        writingGestureKey = .rightOption
        voiceGestureKey = .rightCommand
        HotkeyManager.shared.reload()
    }
}

/// Tap/hold gestures on a lone modifier key: a quick clean tap, or
/// press-and-hold (push-to-talk). Using it as a modifier (⌥+key) is neither. Pure, so it is
/// unit-testable; the caller drives the hold timer.
struct TapHoldDetector {
    enum Release { case none, tap, holdEnded }

    var holdThreshold: TimeInterval = 0.25
    private var downAt: TimeInterval?
    private(set) var holding = false

    mutating func keyDown(at time: TimeInterval) {
        downAt = time
        holding = false
    }

    /// Called when the hold timer fires; true when this press becomes a hold.
    mutating func holdTimerFired(at time: TimeInterval) -> Bool {
        guard let downAt, !holding, time - downAt >= holdThreshold else { return false }
        holding = true
        return true
    }

    mutating func keyUp(at time: TimeInterval) -> Release {
        defer { downAt = nil; holding = false }
        if holding { return .holdEnded }
        guard let downAt else { return .none }
        return time - downAt < holdThreshold ? .tap : .none
    }

    /// Another key while it is down = modifier use. A hold already recording
    /// keeps going until the key is released.
    mutating func interrupt() {
        if !holding { downAt = nil }
    }
}

/// Single vs double tap. A tap waits `window` for a second one, so the
/// single-tap action runs only once a double tap is ruled out.
struct DoubleTapDetector {
    enum Result: Equatable { case none, single, double }
    var window: TimeInterval = 0.35
    private var pendingTapAt: TimeInterval?

    mutating func tap(at t: TimeInterval) -> Result {
        if let first = pendingTapAt, t - first <= window {
            pendingTapAt = nil
            return .double
        }
        pendingTapAt = t
        return .none
    }

    mutating func windowExpired(at t: TimeInterval) -> Result {
        guard let first = pendingTapAt, t - first >= window else { return .none }
        pendingTapAt = nil
        return .single
    }

    /// Another key between taps: it was neither (⌥ used as a modifier).
    mutating func interrupt() { pendingTapAt = nil }
}

/// Right ⌘ voice gesture. Capture starts silently at every key-down so the
/// first word is never lost; the gesture then decides what it was:
/// - hold past `holdThreshold`: push-to-talk, release finishes;
/// - tap, then key-down again within `doubleTapWindow`: hands-free, keeps
///   listening with the key released;
/// - any press while hands-free: finish;
/// - a lone tap, or ⌘ used as a modifier: drop the silent capture.
struct VoiceKeyGesture {
    enum Action: Equatable { case none, startSilently, showHold, finish, startHandsFree, discard }

    var holdThreshold: TimeInterval = 0.25
    var doubleTapWindow: TimeInterval = 0.35

    private enum State { case idle, pressed(at: TimeInterval), holding, awaitingSecondTap(tapUpAt: TimeInterval), handsFree }
    private var state: State = .idle
    /// The key-up of a press that already acted on key-down (stop, or the
    /// double-tap's second press) does nothing.
    private var swallowNextUp = false

    var isHolding: Bool { if case .holding = state { return true } else { return false } }

    /// `dictating`: whether a dictation is actually running (it may have been
    /// ended by the Done button or ⌥D while this thought it was hands-free).
    mutating func keyDown(at t: TimeInterval, dictating: Bool) -> Action {
        switch state {
        case .handsFree where dictating:
            state = .idle
            swallowNextUp = true
            return .finish
        case .awaitingSecondTap(let up) where t - up <= doubleTapWindow:
            state = .handsFree
            swallowNextUp = true
            return .startHandsFree
        default:
            state = .pressed(at: t)
            swallowNextUp = false
            return dictating ? .none : .startSilently
        }
    }

    mutating func holdTimerFired(at t: TimeInterval) -> Action {
        guard case .pressed(let down) = state, t - down >= holdThreshold else { return .none }
        state = .holding
        return .showHold
    }

    mutating func keyUp(at t: TimeInterval) -> Action {
        if swallowNextUp { swallowNextUp = false; return .none }
        switch state {
        case .holding:
            state = .idle
            return .finish
        case .pressed(let down) where t - down < holdThreshold:
            state = .awaitingSecondTap(tapUpAt: t)   // keep the silent capture for a possible second tap
            return .none
        case .pressed:
            state = .idle
            return .discard
        default:
            return .none
        }
    }

    /// No second tap came in time: it was a lone tap.
    mutating func doubleTapWindowExpired(at t: TimeInterval) -> Action {
        guard case .awaitingSecondTap(let up) = state, t - up >= doubleTapWindow else { return .none }
        state = .idle
        return .discard
    }

    /// Another key while pressed or between taps = ⌘ used as a modifier.
    /// A hold or hands-free dictation keeps going.
    mutating func interrupt() -> Action {
        switch state {
        case .pressed, .awaitingSecondTap:
            state = .idle
            return .discard
        default:
            return .none
        }
    }
}

@MainActor
public final class HotkeyManager {
    public static let shared = HotkeyManager()

    private var hotKeyRefs: [EventHotKeyRef] = []
    private var eventHandler: EventHandlerRef?
    private var lastTriggerTime: TimeInterval = 0

    private init() {}

    public func start() {
        stop()

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let target = GetApplicationEventTarget()

        let handlerResult = InstallEventHandler(
            target,
            { (_, event, _) -> OSStatus in
                var hotKeyID = EventHotKeyID()
                let parameterResult = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard parameterResult == noErr else { return parameterResult }

                guard hotKeyID.signature == OSType(0x47454D41) else { return noErr }
                let id = hotKeyID.id
                Task { @MainActor in
                    // The hotkey swallows its key, so the keyDown monitor never
                    // sees it: Right ⌥ + K must not also count as a Right ⌥ tap.
                    HotkeyManager.shared.interruptGestures()
                    if id == ShortcutAction.dictation.hotKeyID {
                        SpeechToTextService.shared.toggleRecording()
                    } else if id == ShortcutAction.clipboard.hotKeyID {
                        ClipboardPopupController.shared.toggle()
                    } else if id == ShortcutAction.keepAwake.hotKeyID {
                        CaffeinateService.shared.toggleFromShortcut()
                    } else if id == ShortcutAction.suggestions.hotKeyID {
                        SelectionAffordanceController.shared.showSuggestionsAtCaret()
                    } else if id == ShortcutAction.quickFix.hotKeyID {
                        SelectionAffordanceController.shared.quickFixAtCaret()
                    } else if id == ShortcutAction.windowPicker.hotKeyID {
                        WindowSnapHUDController.shared.toggle()
                    } else if id == ShortcutAction.prompts.hotKeyID {
                        PromptsPopupController.shared.toggle()
                    } else if id == ShortcutAction.expandSnippet.hotKeyID {
                        // ⌥Tab also cycles tones on the rephrase card: that wins while it's up.
                        if FloatingPanelController.shared.isPresented {
                            FloatingPanelController.shared.performPopupAction(.cycleTone)
                        } else {
                            PromptStore.shared.expandAtCaret()
                        }
                    } else if let windowLayout = WindowTileLayout.from(hotKeyID: id) {
                        WindowSnapService.shared.snap(windowLayout)
                    } else {
                        HotkeyManager.shared.triggerAssistant()
                    }
                }
                return noErr
            },
            1,
            &eventType,
            nil,
            &eventHandler
        )

        if handlerResult == noErr {
            ShortcutStore.shared.registrationFailed.removeAll()
            // Only active modules and non-unset shortcuts register Carbon hotkeys.
            for action in ShortcutAction.allCases where Self.isModuleOn(for: action) {
                guard let combo = ShortcutStore.shared.activeCombo(action) else { continue }
                let ok = registerHotKey(keyCode: combo.keyCode, modifiers: combo.modifiers, id: action.hotKeyID)
                if !ok {
                    ShortcutStore.shared.registrationFailed.insert(action)
                }
            }

            let windowService = WindowSnapService.shared
            windowService.registrationFailed.removeAll()
            if windowService.isEnabled && windowService.directShortcutsEnabled {
                for layout in WindowTileLayout.allCases {
                    guard let combo = windowService.activeCombo(layout) else { continue }
                    let ok = registerHotKey(keyCode: combo.keyCode, modifiers: combo.modifiers, id: layout.hotKeyID)
                    if !ok {
                        windowService.registrationFailed.insert(layout)
                    }
                }
            }
        }
        startGestureKeyMonitor()
    }

    private static func isModuleOn(for action: ShortcutAction) -> Bool {
        switch action {
        case .dictation: SpeechToTextService.shared.isEnabled
        case .clipboard: ClipboardService.shared.isEnabled
        case .keepAwake: true                     // the key turns it on, so it works while off
        case .windowPicker: WindowSnapService.shared.isEnabled
        case .prompts, .expandSnippet: PromptStore.shared.isEnabled
        case .rewrite, .rewriteAlt, .rephraseCard, .suggestions, .quickFix: WritingModule.isEnabled
        }
    }

    // MARK: - Right ⌥: tap → hover suggestions, hold → dictation

    private var gestureMonitors: [Any] = []
    private var optionDetector = TapHoldDetector()      // Right ⌥: tap = suggestions, double = fix
    private var optionTaps = DoubleTapDetector()
    private var optionKeyDown = false
    private var voiceGesture = VoiceKeyGesture()         // Right ⌘: voice
    private var commandKeyDown = false
    private var commandPressID = 0

    private func startGestureKeyMonitor() {
        stopGestureKeyMonitor()
        // Off means off: no global key monitors at all, not monitors that return
        // early. Right ⌥ belongs to Writing, Right ⌘ to Voice: needed if either is on.
        guard ShortcutStore.shared.rightOptionEnabled,
              WritingModule.isEnabled || SpeechToTextService.shared.isEnabled else { return }
        let flags: (NSEvent) -> Void = { [weak self] event in
            MainActor.assumeIsolated { self?.handleFlagsChanged(event) }
        }
        let keys: (NSEvent) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                self?.interruptGestures()
                SelectionAffordanceController.shared.dismissKeyboardOpenedSuggestions()
            }
        }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: flags) { gestureMonitors.append(m) }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: keys) { gestureMonitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { flags($0); return $0 }) { gestureMonitors.append(m) }
    }

    private func stopGestureKeyMonitor() {
        gestureMonitors.forEach { NSEvent.removeMonitor($0) }
        gestureMonitors.removeAll()
    }

    private func handleFlagsChanged(_ event: NSEvent) {
        let store = ShortcutStore.shared
        let writingKey = store.writingGestureKey
        let voiceKey = store.voiceGestureKey

        if writingKey != .off, event.keyCode == writingKey.keyCode {
            apply(voiceGesture.interrupt())
            handleWritingModifier(event, trigger: writingKey)
        } else if voiceKey != .off, event.keyCode == voiceKey.keyCode {
            optionDetector.interrupt()
            handleVoiceModifier(event, trigger: voiceKey)
        } else {
            interruptGestures()
        }
    }

    /// Only a physical press counts: synthetic events (around our own ⌘V
    /// paste) can carry the device bit and started phantom dictations.
    private func isPhysicalPress(_ event: NSEvent, deviceBit: UInt, mask: CGEventFlags) -> Bool {
        let flagged = event.modifierFlags.rawValue & deviceBit != 0
        let physical = flagged && CGEventSource.flagsState(.hidSystemState).contains(mask)
        if flagged && !physical {
            Logger(subsystem: "com.uday.loki", category: "voice").info("ignored synthetic modifier press (key \(event.keyCode))")
        }
        return physical
    }

    /// Writing modifier (default Right ⌥): tap = one ready rewrite per tone at
    /// the caret; double-tap = Fix & Polish the text in place.
    private func handleWritingModifier(_ event: NSEvent, trigger: ModifierTriggerKey) {
        let down = isPhysicalPress(event, deviceBit: trigger.deviceBit, mask: trigger.cgMask)
        defer { optionKeyDown = down }
        guard down != optionKeyDown else { return }
        if down {
            optionDetector.keyDown(at: event.timestamp)
            return
        }
        guard optionDetector.keyUp(at: event.timestamp) == .tap else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if optionTaps.tap(at: now) == .double {
            SelectionAffordanceController.shared.quickFixAtCaret()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + optionTaps.window) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.optionTaps.windowExpired(at: ProcessInfo.processInfo.systemUptime) == .single {
                    SelectionAffordanceController.shared.showSuggestionsAtCaret()
                }
            }
        }
    }

    /// Voice modifier (default Right ⌘): hold to talk, double-tap for hands-free, tap to stop.
    private func handleVoiceModifier(_ event: NSEvent, trigger: ModifierTriggerKey) {
        let down = isPhysicalPress(event, deviceBit: trigger.deviceBit, mask: trigger.cgMask)
        defer { commandKeyDown = down }
        guard down != commandKeyDown, SpeechToTextService.shared.isEnabled else { return }
        let stt = SpeechToTextService.shared
        if down {
            apply(voiceGesture.keyDown(at: event.timestamp, dictating: stt.isRecording && !stt.isSpeculative))
            commandPressID += 1
            let press = commandPressID
            DispatchQueue.main.asyncAfter(deadline: .now() + voiceGesture.holdThreshold) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, press == self.commandPressID, self.commandKeyDown else { return }
                    self.apply(self.voiceGesture.holdTimerFired(at: ProcessInfo.processInfo.systemUptime))
                }
            }
        } else {
            apply(voiceGesture.keyUp(at: ProcessInfo.processInfo.systemUptime))
            let press = commandPressID
            DispatchQueue.main.asyncAfter(deadline: .now() + voiceGesture.doubleTapWindow) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, press == self.commandPressID else { return }   // a new press came: it decides
                    self.apply(self.voiceGesture.doubleTapWindowExpired(at: ProcessInfo.processInfo.systemUptime))
                }
            }
        }
    }

    private func apply(_ action: VoiceKeyGesture.Action) {
        let stt = SpeechToTextService.shared
        switch action {
        case .none: break
        case .startSilently:
            Task { await stt.startRecording(showIndicator: false) }
        case .showHold:
            SelectionAffordanceController.shared.dismissKeyboardOpenedSuggestions()
            stt.confirmSpeculativeRecording()
        case .startHandsFree:
            SelectionAffordanceController.shared.dismissKeyboardOpenedSuggestions()
            stt.confirmHandsFreeRecording()
        case .finish:
            stt.stopRecordingAndFinalize()
        case .discard:
            stt.cancelSpeculativeRecording()
        }
    }

    /// Another key while a gesture key is down = modifier use. Popups that
    /// swallow keys (the clipboard history) call this, since the global
    /// keyDown monitor never sees those keys.
    func interruptGestures() {
        optionDetector.interrupt()
        optionTaps.interrupt()
        apply(voiceGesture.interrupt())
    }

    /// Re-registers every shortcut after the user changes one.
    public func reload() { start() }

    @discardableResult
    private func registerHotKey(keyCode: UInt32, modifiers: UInt32, id: UInt32) -> Bool {
        let hotKeyID = EventHotKeyID(signature: OSType(0x47454D41), id: id) // 'GEMA'
        var ref: EventHotKeyRef?
        let regResult = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if regResult == noErr, let ref = ref {
            hotKeyRefs.append(ref)
            return true
        }
        return false
    }

    public func stop() {
        stopGestureKeyMonitor()
        for ref in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()

        if let handler = eventHandler {
            RemoveEventHandler(handler)
            eventHandler = nil
        }
    }

    public func triggerAssistant() {
        guard WritingModule.isEnabled else { return }
        // Debounce double-taps of the hotkey.
        let now = Date().timeIntervalSince1970
        guard now - lastTriggerTime > 0.25 else { return }
        lastTriggerTime = now

        if FloatingPanelController.shared.isPresented {
            FloatingPanelController.shared.hide()
            return
        }

        let caret = AccessibilityService.shared.getCaretContext()
        FloatingPanelController.shared.show(for: caret)
    }
}
