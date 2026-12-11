import AppKit
import Foundation
import SwiftUI

final class KeyablePanel: NSPanel {
    /// macOS keeps every window of a hidden app off screen, so with Loki hidden
    /// (launched hidden, or ⌘H) the listening pill and the popups opened unseen.
    /// Unhide first, without activating: focus stays where it is.
    /// ponytail: this also brings back a main window hidden with ⌘H; order it out first if that bothers anyone.
    override func orderFrontRegardless() {
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        super.orderFrontRegardless()
    }

    /// Gate for key-window status. A panel that can become key steals
    /// keyboard focus from the host editor on mouse click even though it
    /// never activates the app, silently swallowing typed characters
    /// (ISSUE-009). Only the interactive empty mode opts in; the icon,
    /// hover list, and caret-mode popup must leave this false.
    var allowsKeyWindow = false
    /// Rephrase card only: a click *inside a text field* (the editable
    /// Original) makes the panel key so you can type there. Clicks anywhere
    /// else — tones, Apply, Copy — still never take focus, so ISSUE-009
    /// stays fixed, and presenting the card never steals focus either.
    var becomesKeyOnTextFieldClick = false

    override var canBecomeKey: Bool {
        return allowsKeyWindow
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, becomesKeyOnTextFieldClick, !allowsKeyWindow,
           let hit = contentView?.superview?.hitTest(event.locationInWindow),
           Self.isTextInput(hit) {
            allowsKeyWindow = true
            makeKey()                   // non-activating panel: the host app stays active
        }
        super.sendEvent(event)
    }

    /// True for a text field / text view or anything inside one (SwiftUI's
    /// TextField hosts an AppKit text control).
    static func isTextInput(_ view: NSView) -> Bool {
        var current: NSView? = view
        while let v = current {
            if v is NSTextView || (v is NSTextField && (v as! NSTextField).isEditable) { return true }
            current = v.superview
        }
        return false
    }

    override var canBecomeMain: Bool {
        return false
    }
}

/// On-demand fitting size measurement for borderless overlay hosting views
/// whose `sizingOptions` is `[]` at rest.
@MainActor
protocol MeasuredHostingView: AnyObject {
    func measuredSize() -> CGSize
}

/// Hosting view that accepts the very first click, so controls in
/// non-activating panels respond immediately instead of the click being
/// swallowed to focus the window.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content>, MeasuredHostingView {
    private var isMeasuringSize = false

    required init(rootView: Content) {
        super.init(rootView: rootView)
        sizingOptions = []
    }

    @objc required dynamic init?(coder aDecoder: NSCoder) {
        super.init(coder: aDecoder)
        sizingOptions = []
    }

    override var needsLayout: Bool {
        get { super.needsLayout }
        set {
            if newValue, !isMeasuringSize, let window, !window.isVisible {
                return
            }
            super.needsLayout = newValue
        }
    }

    // A size change must reach SwiftUI even while hidden: panels are sized before
    // they are shown, and a dropped request left the old layout clipped.
    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { super.needsLayout = true }
    }

    func measuredSize() -> CGSize {
        let previous = sizingOptions
        isMeasuringSize = true
        sizingOptions = [.intrinsicContentSize]
        defer {
            sizingOptions = previous
            isMeasuringSize = false
        }
        layoutSubtreeIfNeeded()
        return fittingSize
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        return true
    }

}

@MainActor
public final class FloatingPanelController: NSObject {
    public static let shared = FloatingPanelController()

    internal var panel: KeyablePanel?
    internal let viewModel = SuggestionsViewModel()
    private var globalKeyMonitor: Any?
    private var localKeyMonitor: Any?
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    var keyEventTap: CFMachPort?
    private var keyEventTapSource: CFRunLoopSource?
    public private(set) var isPresented: Bool = false

    private override init() {
        super.init()
        viewModel.onDismiss = { [weak self] in
            self?.hide()
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            Task { @MainActor [weak self] in
                guard let self, self.isPresented, self.panel?.allowsKeyWindow == false else { return }
                let myPid = ProcessInfo.processInfo.processIdentifier
                if let pid, pid != myPid {
                    var targetPid: pid_t = 0
                    if let el = self.viewModel.currentCaretInfo?.element {
                        AXUIElementGetPid(el, &targetPid)
                    }
                    if targetPid != 0 && pid != targetPid {
                        self.hide()
                    }
                }
            }
        }
    }

    @discardableResult
    private func makePanelIfNeeded() -> KeyablePanel {
        if let panel { return panel }
        let panel = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: 492, height: 236),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnTextFieldClick = true     // the Original field is always editable
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.appearance = MainWindowModel.shared.appearance.nsAppearance

        let hostingView = FirstMouseHostingView(rootView: SuggestionsView(viewModel: viewModel))
        panel.contentView = hostingView

        self.panel = panel
        return panel
    }

    public enum PopupKeyAction: Equatable {
        case dismiss
        case apply
        case cycleTone
    }

    /// Keys the popup owns while it is presented. Anything with an action
    /// here must be consumed before it reaches the host app: in caret
    /// mode the window below still has keyboard focus, so an unconsumed
    /// Escape would also close its sheet/Find bar, and an unconsumed
    /// ⌘↩ could send its message. Plain Return/Tab stay untouched so the
    /// interactive mode's text field keeps working.
    nonisolated static func popupAction(keyCode: UInt16, command: Bool, option: Bool, control: Bool) -> PopupKeyAction? {
        switch keyCode {
        case 53: // Escape
            return .dismiss
        case 36, 76: // Return / keypad Enter: never reaches the app below (it
            // would send the Slack message / confirm a dialog). Plain ↩ applies too.
            return .apply
        case 48: // Tab
            return (option || control) ? .cycleTone : nil
        default:
            return nil
        }
    }

    func performPopupAction(_ action: PopupKeyAction) {
        HotkeyManager.shared.interruptGestures()
        switch action {
        case .dismiss: hide()
        case .apply:
            // ↩ while the Original was edited regenerates; after an error or
            // "no changes" it retries (nothing happens with an empty Original);
            // while loading it applies as soon as the rewrite is ready. Otherwise apply.
            if viewModel.isSuggestionStale {
                viewModel.submitCustomText()
            } else if viewModel.canApply || viewModel.isLoading {
                viewModel.requestApply()
            } else if !viewModel.isLoading && viewModel.generatedText.isEmpty {
                viewModel.submitCustomText()
            }
        case .cycleTone: viewModel.cycleNextTone()
        }
    }

    // MARK: - Key event tap (consumes popup keys before the host app)
    //
    // NSEvent global monitors can only observe, never consume — with the
    // host app frontmost, Escape/⌘↩ handled here would still be delivered
    // to the window below. A session event tap sits before the target app
    // in the event chain and can drop the event outright. It exists only
    // while the popup is presented. If creation fails (Accessibility not
    // trusted), the monitors below remain as an observe-only fallback.

    private func startKeyEventTap() {
        guard keyEventTap == nil else { return }
        let mask: CGEventMask = 1 << CGEventType.keyDown.rawValue
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap,
                                          place: .headInsertEventTap,
                                          options: .defaultTap,
                                          eventsOfInterest: mask,
                                          callback: floatingPanelKeyTapCallback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        keyEventTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        keyEventTapSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func stopKeyEventTap() {
        if let source = keyEventTapSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            keyEventTapSource = nil
        }
        if let tap = keyEventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            keyEventTap = nil
        }
    }

    func reenableKeyEventTap() {
        if let tap = keyEventTap {
            CGEvent.tapEnable(tap: tap, enable: true)
        }
    }

    private func setupEventMonitors() {
        if globalKeyMonitor == nil {
            globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self = self, self.isPresented, self.keyEventTap == nil else { return }
                if let action = Self.popupAction(keyCode: event.keyCode,
                                                 command: event.modifierFlags.contains(.command),
                                                 option: event.modifierFlags.contains(.option),
                                                 control: event.modifierFlags.contains(.control)),
                   !(action == .apply && event.isARepeat) {
                    Task { @MainActor in self.performPopupAction(action) }
                }
            }
        }

        if localKeyMonitor == nil {
            localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self = self, self.isPresented, self.keyEventTap == nil else { return event }
                if let action = Self.popupAction(keyCode: event.keyCode,
                                                 command: event.modifierFlags.contains(.command),
                                                 option: event.modifierFlags.contains(.option),
                                                 control: event.modifierFlags.contains(.control)) {
                    // A held ↩ is swallowed but acts once, as in the key tap.
                    if action == .apply, event.isARepeat { return nil }
                    Task { @MainActor in self.performPopupAction(action) }
                    return nil
                }
                return event
            }
        }

        if globalMouseMonitor == nil {
            globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
                let mouse = NSEvent.mouseLocation
                Task { @MainActor in
                    guard let self, self.isPresented, let panel = self.panel else { return }
                    if !panel.frame.contains(mouse) {
                        self.hide()
                    }
                }
            }
        }

        if localMouseMonitor == nil {
            localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
                let mouse = NSEvent.mouseLocation
                let win = event.window
                MainActor.assumeIsolated {
                    guard let self, self.isPresented, let panel = self.panel else { return }
                    if win !== panel && !panel.frame.contains(mouse) {
                        self.hide()
                    }
                }
                return event
            }
        }
    }

    private func removeEventMonitors() {
        if let globalKeyMonitor = globalKeyMonitor {
            NSEvent.removeMonitor(globalKeyMonitor)
            self.globalKeyMonitor = nil
        }
        if let localKeyMonitor = localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        if let globalMouseMonitor = globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
        if let localMouseMonitor = localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
            self.localMouseMonitor = nil
        }
    }

    /// True when `caretRect` carries real screen coordinates (including negative
    /// coordinates on displays arranged left of or below the primary monitor).
    nonisolated static func hasValidCaretOrigin(_ caretRect: CGRect) -> Bool {
        abs(caretRect.origin.x) > 10 || abs(caretRect.origin.y) > 10
    }

    static func panelOrigin(caretRect: CGRect, panelSize: CGSize, visibleFrame: CGRect) -> CGPoint {
        var x = caretRect.origin.x
        var y = caretRect.origin.y - panelSize.height - 8

        if y < visibleFrame.minY {
            y = caretRect.origin.y + caretRect.height + 8
        }

        x = max(visibleFrame.minX + 16, min(x, visibleFrame.maxX - panelSize.width - 16))
        y = max(visibleFrame.minY + 16, min(y, visibleFrame.maxY - panelSize.height - 16))
        return CGPoint(x: x, y: y)
    }

    /// Positions and presents the panel anchored at the caret or centered on screen.
    public func show(for caret: CaretInfo?) {
        let mouseLocation = NSEvent.mouseLocation
        // No screen (display reconfiguring): skip before claiming keys, or Esc/⌘↩ stay swallowed with nothing shown.
        guard let fallbackScreen = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) }) ?? NSScreen.main ?? NSScreen.screens.first else { return }

        let panel = makePanelIfNeeded()
        panel.appearance = MainWindowModel.shared.appearance.nsAppearance

        isPresented = true
        setupEventMonitors()
        startKeyEventTap()

        if let caret = caret, !caret.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // Text detected at caret: auto-stream in non-activating mode
            viewModel.presentForCaret(caret)
            let measuredHeight = (panel.contentView as? MeasuredHostingView)?.measuredSize().height ?? 232
            let fittedHeight = max(224, measuredHeight)
            let panelSize = CGSize(width: 492, height: fittedHeight)

            let panelOrigin: CGPoint
            if Self.hasValidCaretOrigin(caret.screenRect) {
                guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(caret.screenRect) }) ?? NSScreen.main ?? NSScreen.screens.first else { return }  // no screen (display reconfiguring): skip, don't crash
                panelOrigin = Self.panelOrigin(caretRect: caret.screenRect, panelSize: panelSize, visibleFrame: screen.visibleFrame)
            } else {
                let screenFrame = fallbackScreen.visibleFrame
                panelOrigin = CGPoint(
                    x: screenFrame.minX + (screenFrame.width - panelSize.width) / 2,
                    y: screenFrame.minY + (screenFrame.height - panelSize.height) * 0.65
                )
            }
            panel.setFrame(NSRect(x: panelOrigin.x, y: panelOrigin.y, width: panelSize.width, height: panelSize.height), display: true)
            panel.allowsKeyWindow = false
            panel.orderFrontRegardless()
            panel.contentView?.needsLayout = true
        } else {
            // Empty / interactive mode: deliberately make key and activate so the
            // user can type into the input field; caret mode never does this.
            if let caret = caret {
                viewModel.presentEmptyWithCaret(caret)
            } else {
                viewModel.presentEmpty()
            }
            let measuredHeight = (panel.contentView as? MeasuredHostingView)?.measuredSize().height ?? 284
            let fittedHeight = max(276, measuredHeight)
            let panelSize = CGSize(width: 492, height: fittedHeight)

            let panelOrigin: CGPoint
            if let caret = caret, Self.hasValidCaretOrigin(caret.screenRect) {
                guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(caret.screenRect) }) ?? NSScreen.main ?? NSScreen.screens.first else { return }  // no screen (display reconfiguring): skip, don't crash
                panelOrigin = Self.panelOrigin(caretRect: caret.screenRect, panelSize: panelSize, visibleFrame: screen.visibleFrame)
            } else {
                let screenFrame = fallbackScreen.visibleFrame
                panelOrigin = CGPoint(
                    x: screenFrame.minX + (screenFrame.width - panelSize.width) / 2,
                    y: screenFrame.minY + (screenFrame.height - panelSize.height) * 0.65
                )
            }

            panel.setFrame(NSRect(x: panelOrigin.x, y: panelOrigin.y, width: panelSize.width, height: panelSize.height), display: true)
            panel.allowsKeyWindow = true
            panel.makeKeyAndOrderFront(nil)
            panel.contentView?.needsLayout = true
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    /// Presents the panel pre-filled with a suggestion picked from the hover list.
    public func showWithSuggestion(caret: CaretInfo, tone: TonePreset, suggestion: String) {
        let app = AccessibilityService.shared.resolveTargetApp()
        showWithSuggestion(caret: caret, tone: tone, suggestion: suggestion,
                           targetApp: app)
    }

    func showWithSuggestion(caret: CaretInfo, tone: TonePreset, suggestion: String,
                            targetApp: NSRunningApplication?) {
        let panel = makePanelIfNeeded()
        panel.appearance = MainWindowModel.shared.appearance.nsAppearance

        isPresented = true
        setupEventMonitors()
        startKeyEventTap()
        viewModel.presentWithSuggestion(caret, tone: tone, suggestion: suggestion,
                                        targetApp: targetApp)
        let measuredHeight = (panel.contentView as? MeasuredHostingView)?.measuredSize().height ?? 232
        let fittedHeight = max(224, measuredHeight)
        let panelSize = CGSize(width: 492, height: fittedHeight)
        let caretRect = caret.screenRect
        let origin: CGPoint
        if Self.hasValidCaretOrigin(caretRect) {
            guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(caretRect) })
                ?? NSScreen.main ?? NSScreen.screens.first else { return }
            origin = Self.panelOrigin(caretRect: caretRect, panelSize: panelSize, visibleFrame: screen.visibleFrame)
        } else {
            let mouseLocation = NSEvent.mouseLocation
            guard let fallbackScreen = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) })
                ?? NSScreen.main ?? NSScreen.screens.first else { return }
            let screenFrame = fallbackScreen.visibleFrame
            origin = CGPoint(
                x: screenFrame.minX + (screenFrame.width - panelSize.width) / 2,
                y: screenFrame.minY + (screenFrame.height - panelSize.height) * 0.65
            )
        }

        panel.setFrame(NSRect(x: origin.x, y: origin.y, width: panelSize.width, height: panelSize.height), display: true)
        panel.allowsKeyWindow = false
        panel.orderFrontRegardless()
        panel.contentView?.needsLayout = true
    }

    public func hide() {
        isPresented = false
        // Every close path (Esc, outside click, app switch, hotkey) ends the rewrite;
        // a hidden card must not keep the local model generating.
        viewModel.cancelStream()
        InfoTooltipPanel.shared.dismissAll()
        stopKeyEventTap()
        removeEventMonitors()
        panel?.allowsKeyWindow = false
        panel?.resignKey()
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    public var isVisible: Bool {
        isPresented
    }
}

/// Session-tap callback. Runs on the main run loop (the source is added
/// there), before the target app receives the event. Returning nil drops
/// the event so the window below never sees keys the popup handled.
private func floatingPanelKeyTapCallback(proxy: CGEventTapProxy,
                                         type: CGEventType,
                                         event: CGEvent,
                                         userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let controller = Unmanaged<FloatingPanelController>.fromOpaque(userInfo).takeUnretainedValue()

    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        MainActor.assumeIsolated { controller.reenableKeyEventTap() }
        return Unmanaged.passUnretained(event)
    }
    guard type == .keyDown else { return Unmanaged.passUnretained(event) }

    let flags = event.flags
    let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
    // Typing in the card's own Original field (panel is key): a plain ↩ goes
    // to that field (regenerate), which is ours, not the app below.
    let cardHasFocus = MainActor.assumeIsolated { controller.panel?.isKeyWindow ?? false }
    if cardHasFocus, keyCode == 36 || keyCode == 76, !flags.contains(.maskCommand), !flags.contains(.maskAlternate) {
        return Unmanaged.passUnretained(event)
    }
    guard let action = FloatingPanelController.popupAction(
        keyCode: UInt16(event.getIntegerValueField(.keyboardEventKeycode)),
        command: flags.contains(.maskCommand),
        option: flags.contains(.maskAlternate),
        control: flags.contains(.maskControl)
    ) else {
        return Unmanaged.passUnretained(event)
    }

    // A held ↩ is swallowed but acts once: a rewrite that fails at once
    // would otherwise be retried on every key repeat.
    if action == .apply, event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return nil }
    MainActor.assumeIsolated { controller.performPopupAction(action) }
    return nil
}
