import AppKit
import Foundation
import os
import SwiftUI

/// Grammarly-style anchor: the icon lives at a fixed spot of the focused
/// text input — just outside one of its corners, or next to the typing cursor.
/// The anchor is field-relative, so the icon lands in the same spot of
/// every input in every app. Dragging snaps to the nearest corner.
public enum IconAnchor: String, CaseIterable {
    case bottomRight
    case bottomLeft
    case topRight
    case topLeft
    case nearCaret

    public var title: String {
        switch self {
        case .bottomRight: return "Input Corner: Bottom-Right"
        case .bottomLeft: return "Input Corner: Bottom-Left"
        case .topRight: return "Input Corner: Top-Right"
        case .topLeft: return "Input Corner: Top-Left"
        case .nearCaret: return "Next to Cursor"
        }
    }

    static var corners: [IconAnchor] { [.bottomRight, .bottomLeft, .topRight, .topLeft] }
}

/// Polls the focused app for a stable text selection and shows a floating
/// sparkles icon next to it. Hovering the icon lists one fixed version per
/// tone; clicking the icon or a row opens the main popup pre-filled.
@MainActor
public final class SelectionAffordanceController {
    public static let shared = SelectionAffordanceController()

    private struct SelectionIdentity: Equatable {
        let pid: pid_t
        let location: Int
        let length: Int
        let text: String
    }

    private var timer: Timer?
    private var activityMonitor: Any?
    private var lastActivity = Date.distantPast
    private var mouseDragged = false
    /// Polling stops this long after the last key press or selection.
    static let pollIdleLimit: TimeInterval = 8
    internal var iconPanel: NSPanel?
    internal var hoverPanel: NSPanel?
    private let inlineWords = InlineWordSuggestions()
    internal let hoverModel = HoverSuggestionsModel()

    internal enum Mode {
        case selection
        case field
    }

    internal var mode: Mode = .selection
    private var lastIdentity: SelectionIdentity?
    private var stableTicks = 0
    internal var currentCaret: CaretInfo?
    internal var currentField: FocusedFieldInfo?
    private var currentTargetApplication: NSRunningApplication?
    private var lastFieldText: String = ""
    private var fieldStableTicks = 0
    private var missingTicks = 0
    internal var iconVisible = false
    internal var hoverVisible = false {
        // While the list is up, Return and Escape belong to it (design system
        // §5): a leaked Return sends the message below, Escape closes its sheet.
        didSet {
            guard hoverVisible != oldValue else { return }
            hoverVisible ? hoverKeyTap.start() : hoverKeyTap.stop()
        }
    }

    enum HoverKeyAction: Equatable { case close, applyDefault }

    /// Keys the suggestion list consumes: Escape closes it, Return applies the
    /// default tone's suggestion (or does nothing while it's loading).
    nonisolated static func hoverKeyAction(keyCode: Int64) -> HoverKeyAction? {
        switch keyCode {
        case 53: return .close
        case 36, 76: return .applyDefault
        default: return nil
        }
    }

    private lazy var hoverKeyTap = KeyConsumerTap { [weak self] keyCode, _, _, _ in
        guard let self, let action = Self.hoverKeyAction(keyCode: keyCode) else { return false }
        HotkeyManager.shared.interruptGestures()
        switch action {
        case .close:
            self.hideHover()
        case .applyDefault:
            if self.hoverModel.expandedSpelling != nil { return true }
            let tone = SuggestionsViewModel.preferredInitialTone()
            if self.hoverModel.displayMode == .tones, case .loaded(let text)? = self.hoverModel.states[tone] {
                self.applyToneSuggestion(tone: tone, suggestion: text)
            } else if self.hoverModel.displayMode == .corrections, let first = self.hoverModel.issues.first {
                self.applyFix(first)
            }
        }
        return true
    }
    /// The list was opened from the keyboard (Right ⌥ tap), not by hovering
    /// the icon: polling pauses and the next keypress closes it.
    private var keyboardOpenedHover = false
    private var iconHovered = false
    private var listHovered = false
    private var hoverShowTask: Task<Void, Never>?
    private var hoverHideTask: Task<Void, Never>?
    private var mouseMonitors: [Any] = []
    private var monitoredIconHover: Bool?
    private var monitoredListHover: Bool?

    // MARK: - Placement state

    static let iconSize = CGSize(width: 44, height: 44)

    private static let anchorKey = "iconAnchor"
    private static let legacyPlacementModeKey = "iconPlacementMode"
    private static let legacyCustomOriginXKey = "iconCustomOriginX"
    private static let legacyCustomOriginYKey = "iconCustomOriginY"
    private static let iconHiddenKey = "iconHidden"

    private var isDraggingIcon = false
    private var dragStartOrigin: CGPoint?
    private var suppressTapUntil: Date = .distantPast
    private var forceReposition = true
    private var lastSelectionRect: CGRect?
    private var lastFieldRect: CGRect?
    private var lastObservedFieldRect: CGRect?
    private var lastCaretRect: CGRect?

    /// Returns true when the field's horizontal position, width, or top edge
    /// moved between poll ticks (e.g. window drag or resize), so the floating
    /// icon hides while the window is in motion instead of lagging behind it.
    static func isFieldFrameMoving(previous: CGRect?, current: CGRect, tolerance: CGFloat = 1.5) -> Bool {
        guard let previous else { return false }
        return abs(previous.minX - current.minX) > tolerance
            || abs(previous.width - current.width) > tolerance
            || abs(previous.maxY - current.maxY) > tolerance
    }

    public var anchor: IconAnchor {
        let defaults = UserDefaults.standard
        if let raw = defaults.string(forKey: Self.anchorKey),
           let saved = IconAnchor(rawValue: raw) {
            return saved
        }
        // Migrate from the old free-placement modes: only "near the text"
        // carries over; absolute screen positions become the field corner.
        if defaults.string(forKey: Self.legacyPlacementModeKey) == "nearSelection" {
            return .nearCaret
        }
        return .bottomRight
    }

    public var isIconHidden: Bool {
        UserDefaults.standard.bool(forKey: Self.iconHiddenKey)
    }

    public func setAnchor(_ anchor: IconAnchor) {
        let defaults = UserDefaults.standard
        defaults.set(anchor.rawValue, forKey: Self.anchorKey)
        defaults.removeObject(forKey: Self.legacyPlacementModeKey)
        defaults.removeObject(forKey: Self.legacyCustomOriginXKey)
        defaults.removeObject(forKey: Self.legacyCustomOriginYKey)
        forceReposition = true
        refreshIconContent()
        if iconVisible {
            presentIcon(selectionRect: lastSelectionRect, fieldRect: lastFieldRect, caretRect: lastCaretRect)
        }
    }

    public func setIconHidden(_ hidden: Bool) {
        UserDefaults.standard.set(hidden, forKey: Self.iconHiddenKey)
        if hidden {
            hideAll(reason: "iconHiddenByUser")
            stop()
        } else {
            start()
        }
    }

    private init() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.dismissForAppSwitch()
            }
        }
    }

    /// Waits for typing or a text selection in another app before reading its
    /// focused field, then polls until `pollIdleLimit` passes with no more of
    /// either. Hidden, the icon costs nothing: no timer, no monitors.
    public func start() {
        guard activityMonitor == nil, !isIconHidden, WritingModule.isEnabled else { return }
        activityMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.keyDown, .leftMouseDragged, .leftMouseUp]
        ) { [weak self] event in
            MainActor.assumeIsolated { self?.userActivity(event) }
        }
    }

    public func stop() {
        if let activityMonitor { NSEvent.removeMonitor(activityMonitor) }
        activityMonitor = nil
        stopPolling()
        stopMouseMonitoring()
        hideAll()
    }

    /// No field is read until this says so: a key press, or a mouse drag or
    /// double click that may have selected text. A plain click reads nothing;
    /// while polling is off it only hides an icon that may now be stale.
    private func userActivity(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDragged:
            mouseDragged = true
            return
        case .leftMouseUp:
            let selected = mouseDragged || event.clickCount >= 2
            mouseDragged = false
            guard selected else {
                if timer == nil, iconVisible, !hoverVisible { hideAll(reason: "clickWhileIdle") }
                return
            }
        default:
            break
        }
        lastActivity = Date()
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tick()
            }
        }
        tick()
    }

    private func stopPolling() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: - Mouse-move hover detection

    private func startMouseMonitoring() {
        guard mouseMonitors.isEmpty else { return }
        let handler: (NSEvent) -> Void = { [weak self] event in
            guard let self else { return }
            if event.type == .keyDown {
                self.inlineWords.cancelHover()
                self.hoverShowTask?.cancel()
                if self.hoverVisible && !self.keyboardOpenedHover { self.hideHover() }
            } else {
                self.updateHoverFromMouseLocation()
            }
        }
        let events: NSEvent.EventTypeMask = [.mouseMoved, .keyDown]
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: events, handler: handler) {
            mouseMonitors.append(monitor)
        }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: events, handler: { event in
            handler(event)
            return event
        }) {
            mouseMonitors.append(monitor)
        }
        if let localClick = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [weak self] event in
            self?.inlineWords.outsideClick()
            return event
        }) { mouseMonitors.append(localClick) }
        // Dismiss the hover card immediately when the user clicks outside the
        // floating icon / hover card (Easydict #1325 / #1354).
        if let clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            Task { @MainActor in
                self?.inlineWords.outsideClick()
                guard let self, self.hoverVisible, !self.mouseInsideAffordance() else { return }
                self.hideHover()
            }
        }) {
            mouseMonitors.append(clickMonitor)
        }
    }

    private func stopMouseMonitoring() {
        for monitor in mouseMonitors {
            NSEvent.removeMonitor(monitor)
        }
        mouseMonitors.removeAll()
        monitoredIconHover = nil
        monitoredListHover = nil
    }

    /// Pure hover decision so it can be tested without live windows: the
    /// cursor counts as hovering when it is inside the frame, with the
    /// same 6pt tolerance the hide path already uses.
    static func isHovering(point: CGPoint, frame: CGRect?) -> Bool {
        guard let frame else { return false }
        return frame.insetBy(dx: -6, dy: -6).contains(point)
    }

    private func updateHoverFromMouseLocation() {
        guard iconVisible, !isDraggingIcon, !isIconHidden else { return }
        guard !FloatingPanelController.shared.isPresented else { return }
        let mouse = NSEvent.mouseLocation

        if !hoverVisible { inlineWords.pointerMoved(to: mouse) }

        let inIcon = Self.isHovering(point: mouse, frame: iconPanel?.isVisible == true ? iconPanel?.frame : nil)
        if inIcon != monitoredIconHover {
            monitoredIconHover = inIcon
            iconHoverChanged(inIcon)
        }

        let inList = Self.isHovering(point: mouse, frame: hoverVisible && hoverPanel?.isVisible == true ? hoverPanel?.frame : nil)
        if inList != monitoredListHover {
            monitoredListHover = inList
            listHoverChanged(inList)
        }
    }

    // MARK: - Positioning (internal static for tests)

    /// Places the icon just below the selection's right edge, flipping
    /// above the selection when there is no room below.
    static func iconOrigin(selectionRect: CGRect, iconSize: CGSize, visibleFrame: CGRect) -> CGPoint {
        var x = selectionRect.maxX + 6
        var y = selectionRect.minY - iconSize.height - 4

        if y < visibleFrame.minY + 4 {
            y = selectionRect.maxY + 4
        }

        x = max(visibleFrame.minX + 4, min(x, visibleFrame.maxX - iconSize.width - 4))
        y = max(visibleFrame.minY + 4, min(y, visibleFrame.maxY - iconSize.height - 4))
        return CGPoint(x: x, y: y)
    }

    /// Clamps an arbitrary (e.g. user-dragged) origin inside the visible frame.
    static func clampedOrigin(_ origin: CGPoint, iconSize: CGSize, visibleFrame: CGRect) -> CGPoint {
        let x = max(visibleFrame.minX + 4, min(origin.x, visibleFrame.maxX - iconSize.width - 4))
        let y = max(visibleFrame.minY + 4, min(origin.y, visibleFrame.maxY - iconSize.height - 4))
        return CGPoint(x: x, y: y)
    }

    /// Placement at one of the text field's corners, just outside the
    /// field (below a bottom corner, above a top one, 4pt off its edge) so
    /// the icon never covers the input's own buttons. With no room on
    /// screen it flips to the other side. `nearCaret` is not a corner; it
    /// resolves to the bottom-right spot so corner math always has an answer.
    static func cornerOrigin(anchor: IconAnchor, fieldRect: CGRect, iconSize: CGSize, visibleFrame: CGRect) -> CGPoint {
        let x: CGFloat
        switch anchor {
        case .bottomRight, .topRight, .nearCaret:
            x = fieldRect.maxX - iconSize.width
        case .bottomLeft, .topLeft:
            x = fieldRect.minX
        }
        let below = fieldRect.minY - iconSize.height - 4
        let above = fieldRect.maxY + 4
        let fitsBelow = below >= visibleFrame.minY + 4
        let fitsAbove = above + iconSize.height <= visibleFrame.maxY - 4
        let y: CGFloat
        switch anchor {
        case .bottomRight, .bottomLeft, .nearCaret:
            y = fitsBelow || !fitsAbove ? below : above
        case .topRight, .topLeft:
            y = fitsAbove || !fitsBelow ? above : below
        }
        return clampedOrigin(CGPoint(x: x, y: y), iconSize: iconSize, visibleFrame: visibleFrame)
    }

    /// The corner a drop snaps to: whichever fixed spot of the field is
    /// closest to where the user let go. Dragging moves the icon between
    /// the input's spots; it never leaves it floating mid-screen.
    static func nearestAnchor(dropCenter: CGPoint, fieldRect: CGRect, iconSize: CGSize, visibleFrame: CGRect) -> IconAnchor {
        func distance(_ anchor: IconAnchor) -> CGFloat {
            let origin = cornerOrigin(anchor: anchor, fieldRect: fieldRect, iconSize: iconSize, visibleFrame: visibleFrame)
            return hypot(origin.x + iconSize.width / 2 - dropCenter.x,
                         origin.y + iconSize.height / 2 - dropCenter.y)
        }
        return IconAnchor.corners.min(by: { distance($0) < distance($1) }) ?? .bottomRight
    }

    /// Single placement policy. The icon is always in the vicinity of the
    /// text input: just outside the chosen corner of the field, or next to
    /// the cursor. When no field frame is known (some web/custom inputs),
    /// corners degrade to next-to-the-selection, still beside the text.
    static func resolvedOrigin(anchor: IconAnchor,
                               selectionRect: CGRect?,
                               fieldRect: CGRect?,
                               caretRect: CGRect?,
                               iconSize: CGSize,
                               visibleFrame: CGRect) -> CGPoint {
        switch anchor {
        case .nearCaret:
            if let caretRect {
                return iconOrigin(selectionRect: caretRect, iconSize: iconSize, visibleFrame: visibleFrame)
            }
            if let selectionRect {
                return iconOrigin(selectionRect: selectionRect, iconSize: iconSize, visibleFrame: visibleFrame)
            }
            if let fieldRect {
                return cornerOrigin(anchor: .bottomRight, fieldRect: fieldRect, iconSize: iconSize, visibleFrame: visibleFrame)
            }
        case .bottomRight, .bottomLeft, .topRight, .topLeft:
            if let fieldRect {
                return cornerOrigin(anchor: anchor, fieldRect: fieldRect, iconSize: iconSize, visibleFrame: visibleFrame)
            }
            if let selectionRect {
                return iconOrigin(selectionRect: selectionRect, iconSize: iconSize, visibleFrame: visibleFrame)
            }
        }
        return CGPoint(x: visibleFrame.maxX - iconSize.width - 12, y: visibleFrame.minY + 12)
    }

    // MARK: - Polling

    internal func tick() {
        if isIconHidden || isDraggingIcon || keyboardOpenedHover || inlineWords.isApplying { return }
        // Idle: stop reading the field. A shown icon stays where it is.
        if Date().timeIntervalSince(lastActivity) > Self.pollIdleLimit, !hoverVisible {
            stopPolling()
            return
        }

        if FloatingPanelController.shared.isPresented {
            resetTracking()
            hideAll(reason: "panelPresented")
            return
        }

        guard AccessibilityService.shared.checkAccessibilityPermissions(promptIfNeeded: false) else {
            resetTracking()
            hideAll(reason: "notTrusted")
            return
        }

        let accessibility = AccessibilityService.shared
        // The manual shortcuts can use the last editor when Loki is active.
        // The automatic icon must stay attached to the app in front.
        guard let targetApp = NSWorkspace.shared.frontmostApplication,
              targetApp.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              targetApp.activationPolicy == .regular else {
            dismissForAppSwitch()
            return
        }
        if !AppFilterStore.shared.isAppEnabled(bundleId: targetApp.bundleIdentifier) {
            resetTracking()
            hideAll(reason: "appDisabled")
            return
        }

        guard NSEvent.pressedMouseButtons == 0 else {
            stableTicks = 0
            return
        }

        if let element = accessibility.focusedEditableElement(in: targetApp) {
            if accessibility.isBrowserAddressURL(in: element, app: targetApp)
                || accessibility.isCodeEditor(in: element, app: targetApp) {
                missingTicks = 0
                resetTracking()
                if iconVisible || hoverVisible || currentCaret != nil || currentField != nil {
                    hideAll(reason: "excludedWritingField")
                }
                return
            }
            if let selection = accessibility.selection(in: element) {
                let count = selection.text.trimmingCharacters(in: .whitespacesAndNewlines).count
                if count >= 3 && count <= HoverSuggestionsModel.maxAutoCheckCharacters {
                    tickSelection(selection, field: accessibility.fieldInfo(for: element), pid: targetApp.processIdentifier)
                    return
                }
            }
            if let field = accessibility.fieldInfo(for: element),
               field.fullText.isEmpty || field.fullText.trimmingCharacters(in: .whitespacesAndNewlines).count >= 3 {
                tickField(field, pid: targetApp.processIdentifier)
                return
            }
        }

        missingTicks += 1
        if missingTicks >= 4 {
            resetTracking()
            missingTicks = 0
            let alreadyHidden = !iconVisible && !hoverVisible && currentCaret == nil && currentField == nil
            if !alreadyHidden && !iconHovered && !listHovered && !mouseInsideAffordance() {
                hideAll(reason: "missingTicks")
            }
        }
    }

    private func tickSelection(_ selection: CaretInfo, field: FocusedFieldInfo?, pid: pid_t) {
        inlineWords.reset()
        missingTicks = 0
        if mode != .selection {
            mode = .selection
            hoverModel.displayMode = .tones
            hoverModel.badgeCount = nil
            hoverModel.cancelCheck()
            fieldStableTicks = 0
        }

        let identity = SelectionIdentity(
            pid: pid,
            location: selection.range.location,
            length: selection.range.length,
            text: selection.text
        )

        let sameSelection = identity == lastIdentity
        if sameSelection {
            stableTicks += 1
        } else {
            if let previous = lastIdentity, previous.pid != identity.pid {
                lastFieldRect = nil
                lastCaretRect = nil
                forceReposition = true
            }
            lastIdentity = identity
            stableTicks = 1
            MLXServerController.shared.noteUse()     // a rewrite may be next: load the model now
            if hoverVisible && !iconHovered && !listHovered {
                hideHover()
            }
        }
        let app = NSRunningApplication(processIdentifier: pid)
        let usesParser = WritingEditor(bundleIdentifier: app?.bundleIdentifier) != .generic
        if hoverVisible && !sameSelection && (usesParser || hoverModel.spelling != nil) { hideHover() }
        if !usesParser || !hoverVisible || !sameSelection || currentCaret?.element != selection.element {
            currentCaret = selection
        }
        currentField = nil
        currentTargetApplication = app

        if hoverVisible, let currentCaret {
            hoverModel.load(text: currentCaret.text, writingDraft: currentCaret.writingDraft)
        }

        if let field {
            lastFieldRect = field.elementRect
            lastCaretRect = field.caretRect
        } else {
            lastFieldRect = nil
            lastCaretRect = nil
        }

        if stableTicks >= 2 || iconVisible {
            showIcon(for: selection)
        }
    }

    private func tickField(_ field: FocusedFieldInfo, pid: pid_t) {
        missingTicks = 0
        if field.fullText.isEmpty {
            resetTracking()
            if iconVisible || hoverVisible || currentCaret != nil || currentField != nil {
                hideAll(reason: "emptyField")
            }
            return
        }
        if mode != .field {
            mode = .field
            hoverModel.displayMode = .corrections
            hoverModel.invalidateCheck()
            resetTracking()
        }

        if Self.isFieldFrameMoving(previous: lastObservedFieldRect, current: field.elementRect) {
            inlineWords.reset()
            lastObservedFieldRect = field.elementRect
            fieldStableTicks = 1
            forceReposition = true
            hideHover()
            hideIcon()
            return
        }
        lastObservedFieldRect = field.elementRect

        if field.fullText == lastFieldText {
            fieldStableTicks += 1
        } else {
            inlineWords.reset()
            if hoverVisible, hoverModel.spelling != nil { hideHover() }
            lastFieldText = field.fullText
            fieldStableTicks = 1
            MLXServerController.shared.noteUse()     // typing: load the model before it's asked for
        }
        currentField = field
        currentCaret = nil
        currentTargetApplication = NSRunningApplication(processIdentifier: pid)

        if fieldStableTicks >= 2 {
            showIcon(forField: field)
            if !hoverVisible { inlineWords.update(field, editor: WritingEditor(bundleIdentifier: currentTargetApplication?.bundleIdentifier)) }
        }

        hoverModel.scheduleCheck(in: field)
    }

    private func resetTracking() {
        lastIdentity = nil
        lastObservedFieldRect = nil
        stableTicks = 0
        fieldStableTicks = 0
    }

    private func dismissForAppSwitch() {
        resetTracking()
        missingTicks = 0
        lastFieldText = ""
        isDraggingIcon = false
        dragStartOrigin = nil
        if iconVisible || hoverVisible || currentCaret != nil || currentField != nil {
            hideAll(reason: "appSwitched")
        }
    }

    // MARK: - Icon panel

    private func makeIconPanelIfNeeded() -> NSPanel {
        if let iconPanel { return iconPanel }

        let panel = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.iconSize.width, height: Self.iconSize.height),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.acceptsMouseMovedEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = FirstMouseHostingView(rootView: makeIconView())

        self.iconPanel = panel
        return panel
    }

    private func makeIconView() -> SelectionIconView {
        SelectionIconView(
            model: hoverModel,
            anchor: anchor,
            onTap: { [weak self] in self?.openPopupFromIcon() },
            onDragChanged: { [weak self] translation in self?.iconDragChanged(translation: translation) },
            onDragEnded: { [weak self] translation in self?.iconDragEnded(translation: translation) },
            onSelectAnchor: { [weak self] spot in self?.setAnchor(spot) },
            onHideIcon: { [weak self] in self?.setIconHidden(true) }
        )
    }

    private func refreshIconContent() {
        guard let iconPanel else { return }
        iconPanel.contentView = FirstMouseHostingView(rootView: makeIconView())
    }

    private func showIcon(for caret: CaretInfo) {
        lastSelectionRect = caret.screenRect
        presentIcon(selectionRect: caret.screenRect, fieldRect: lastFieldRect, caretRect: lastCaretRect)
    }

    private func showIcon(forField field: FocusedFieldInfo) {
        lastFieldRect = field.elementRect
        lastCaretRect = field.caretRect
        presentIcon(selectionRect: lastSelectionRect, fieldRect: field.elementRect, caretRect: field.caretRect)
    }

    private func presentIcon(selectionRect: CGRect?, fieldRect: CGRect?, caretRect: CGRect?) {
        guard !isIconHidden, !isDraggingIcon else { return }
        // Nothing to anchor to: hide rather than park at the screen corner.
        guard fieldRect != nil || selectionRect != nil || (anchor == .nearCaret && caretRect != nil) else {
            hideIcon()
            return
        }
        let panel = makeIconPanelIfNeeded()
        let anchorRect = fieldRect ?? selectionRect ?? panel.frame
        guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchorRect) })
            ?? NSScreen.main ?? NSScreen.screens.first else { return }
        var origin = Self.resolvedOrigin(anchor: anchor,
                                         selectionRect: selectionRect,
                                         fieldRect: fieldRect,
                                         caretRect: caretRect,
                                         iconSize: Self.iconSize,
                                         visibleFrame: screen.visibleFrame)

        // Absorb sub-point jitter only. A 24 pt dead zone left the icon lagging
        // the real corner (e.g. a Slack box growing a line), so its offset varied.
        if panel.isVisible && !forceReposition {
            let current = panel.frame.origin
            if hypot(current.x - origin.x, current.y - origin.y) < 3 {
                origin = current
            }
        }

        let target = NSRect(x: origin.x, y: origin.y, width: Self.iconSize.width, height: Self.iconSize.height)
        if panel.frame != target {
            panel.setFrame(target, display: true)
        }
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
        forceReposition = false
        iconVisible = true
        startMouseMonitoring()
        // Baseline only. The icon appears and moves as you type (Slack's box
        // grows); landing under a resting pointer is not a hover, or the list
        // "opened by itself" while typing.
        pointerAtIconShow = NSEvent.mouseLocation
        monitoredIconHover = Self.isHovering(point: NSEvent.mouseLocation, frame: panel.frame)
    }

    /// Where the pointer was when the icon last appeared or moved.
    private var pointerAtIconShow: CGPoint?

    /// A hover counts only if the pointer has actually moved since the icon
    /// appeared under it (more than 2 pt).
    nonisolated static func isRealHover(pointerNow: CGPoint, pointerAtShow: CGPoint?) -> Bool {
        guard let start = pointerAtShow else { return true }
        return hypot(pointerNow.x - start.x, pointerNow.y - start.y) > 2
    }

    // MARK: - Icon dragging (1:1, no momentum)

    private var dragStartMouse: CGPoint?

    private func iconDragChanged(translation: CGSize) {
        guard let panel = iconPanel else { return }
        let mouse = NSEvent.mouseLocation
        if dragStartOrigin == nil {
            dragStartOrigin = panel.frame.origin
            dragStartMouse = CGPoint(x: mouse.x - translation.width, y: mouse.y + translation.height)
            isDraggingIcon = true
            hoverShowTask?.cancel()
            hideHover()
        }
        guard let startOrigin = dragStartOrigin, let startMouse = dragStartMouse else { return }
        guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(panel.frame) })
            ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let proposed = CGPoint(x: startOrigin.x + (mouse.x - startMouse.x),
                               y: startOrigin.y + (mouse.y - startMouse.y))
        let clamped = Self.clampedOrigin(proposed, iconSize: Self.iconSize, visibleFrame: screen.visibleFrame)
        panel.setFrameOrigin(clamped)
    }

    private func iconDragEnded(translation: CGSize) {
        isDraggingIcon = false
        let mouse = NSEvent.mouseLocation
        let moved = dragStartMouse.map { hypot(mouse.x - $0.x, mouse.y - $0.y) } ?? 0
        dragStartOrigin = nil
        dragStartMouse = nil
        guard let panel = iconPanel else { return }
        guard moved >= 4 else { return }

        suppressTapUntil = Date().addingTimeInterval(0.4)

        if let fieldRect = lastFieldRect {
            guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(fieldRect) })
                ?? NSScreen.main ?? NSScreen.screens.first else { return }
            let dropCenter = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            setAnchor(Self.nearestAnchor(dropCenter: dropCenter,
                                         fieldRect: fieldRect,
                                         iconSize: Self.iconSize,
                                         visibleFrame: screen.visibleFrame))
        } else {
            setAnchor(.nearCaret)
        }
    }

    private func hideIcon() {
        iconPanel?.orderOut(nil)
        iconPanel?.contentView = nil
        iconPanel = nil
        iconVisible = false
        iconHovered = false
        if !hoverVisible { stopMouseMonitoring() }
    }

    // MARK: - Hover list panel

    private func iconHoverChanged(_ hovering: Bool) {
        guard hovering != iconHovered else { return }
        iconHovered = hovering
        hoverHideTask?.cancel()

        if hovering {
            guard Self.isRealHover(pointerNow: NSEvent.mouseLocation, pointerAtShow: pointerAtIconShow) else {
                iconHovered = false             // icon appeared under a resting pointer
                return
            }
            hoverShowTask?.cancel()
            hoverShowTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard !Task.isCancelled, let self, self.iconVisible,
                      Self.isHovering(point: NSEvent.mouseLocation, frame: self.iconPanel?.frame) else { return }
                self.showHover()
            }
        } else {
            hoverShowTask?.cancel()
            scheduleHoverHideIfNeeded()
        }
    }

    private func listHoverChanged(_ hovering: Bool) {
        guard hovering != listHovered else { return }
        listHovered = hovering
        if hovering {
            hoverHideTask?.cancel()
        } else {
            scheduleHoverHideIfNeeded()
        }
    }

    private func mouseInsideAffordance() -> Bool {
        let mouse = NSEvent.mouseLocation
        if let iconPanel, iconPanel.isVisible, iconPanel.frame.insetBy(dx: -6, dy: -6).contains(mouse) {
            return true
        }
        if let hoverPanel, hoverPanel.isVisible, hoverPanel.frame.insetBy(dx: -6, dy: -6).contains(mouse) {
            return true
        }
        return false
    }

    private func scheduleHoverHideIfNeeded() {
        hoverHideTask?.cancel()
        hoverHideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 650_000_000)
            guard !Task.isCancelled, let self else { return }
            if self.mouseInsideAffordance() {
                self.scheduleHoverHideIfNeeded()
                return
            }
            if !self.iconHovered && !self.listHovered {
                self.hideHover()
            }
        }
    }

    private func makeHoverPanelIfNeeded() -> NSPanel {
        if let hoverPanel { return hoverPanel }

        let panel = KeyablePanel.floating(size: CGSize(width: 360, height: 320))
        panel.acceptsMouseMovedEvents = true
        panel.contentView = FirstMouseHostingView(rootView: HoverSuggestionsView(
            model: hoverModel,
            onApplyTone: { [weak self] tone, text in self?.applyToneSuggestion(tone: tone, suggestion: text) },
            onPick: { [weak self] tone, text in self?.openPopupWithSuggestion(tone: tone, suggestion: text) },
            onApplyFix: { [weak self] issue in self?.applyFix(issue) },
            onApplySpelling: { [weak self] word, replacement in
                guard let self, let spelling = self.hoverModel.spelling else { return }
                let applied = spelling.apply(word, replacement: replacement)
                self.hideAll()
                if !applied { FeedbackPill.shared.show("Reopen spelling to check the current draft", symbol: "textformat", tint: UI.writingAccent) }
            },
            onOpenEditor: { [weak self] in self?.openPopupFromIcon() },
            onHoverChanged: { [weak self] hovering in self?.listHoverChanged(hovering) },
            onHeightChanged: { [weak self] in
                // The keyboard-opened list is caret-anchored at a fixed size; leave it.
                guard let self, self.hoverVisible, !self.keyboardOpenedHover, let panel = self.hoverPanel else { return }
                self.layoutHoverPanel(panel)
            }
        ))

        self.hoverPanel = panel
        return panel
    }

    /// Sizes the hover list to its content and places it against the icon.
    /// Frame only: never orders front, makes key or activates.
    @discardableResult
    private func layoutHoverPanel(_ panel: NSPanel) -> Bool {
        guard let iconPanel else { return false }
        let panelSize = CGSize(width: 360, height: HoverSuggestionsView.panelHeight(for: hoverModel))
        let iconFrame = iconPanel.frame
        guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(iconFrame) })
            ?? NSScreen.main ?? NSScreen.screens.first else { return false }
        let visible = screen.visibleFrame

        var x = iconFrame.minX
        var y = iconFrame.minY - panelSize.height - 6
        if y < visible.minY + 8 {
            y = iconFrame.maxY + 6
        }
        x = max(visible.minX + 8, min(x, visible.maxX - panelSize.width - 8))
        y = max(visible.minY + 8, min(y, visible.maxY - panelSize.height - 8))

        panel.setFrame(NSRect(x: x, y: y, width: panelSize.width, height: panelSize.height), display: true)
        return true
    }

    internal func showHover() {
        inlineWords.reset()
        guard iconVisible, iconPanel != nil else { return }
        if currentField != nil, WritingEditor(bundleIdentifier: currentTargetApplication?.bundleIdentifier) != .generic {
            if !keyboardOpenedHover { showSuggestionsAtCaret() }
            return
        }

        if let liveSelection = AccessibilityService.shared.currentSelection(),
           liveSelection.text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 3 {
            mode = .selection
            hoverModel.displayMode = .tones
            hoverModel.badgeCount = nil
            hoverModel.cancelCheck()
            currentCaret = liveSelection
            currentField = nil
            currentTargetApplication = AccessibilityService.shared.resolveTargetApp()
        }

        guard currentCaret != nil || currentField != nil else { return }
        if let caret = currentCaret {
            let prepared = AccessibilityService.shared.prepareWritingTarget(caret)
            guard AccessibilityService.shared.isPlainWritingTarget(prepared) else { return }
            currentCaret = prepared
            hoverModel.showSpelling(for: prepared)
        } else if let field = currentField {
            let caret = AccessibilityService.shared.getCaretContext()
            hoverModel.showSpelling(for: caret.element == field.element && AccessibilityService.shared.isPlainWritingTarget(caret) ? caret : nil)
        }

        let panel = makeHoverPanelIfNeeded()
        guard layoutHoverPanel(panel) else { return }
        panel.orderFrontRegardless()
        hoverVisible = true

        if mode == .selection, let caret = currentCaret {
            hoverModel.load(text: caret.text, writingDraft: caret.writingDraft, retryTimedOut: true)
        } else if let field = currentField {
            hoverModel.scheduleCheck(in: field)
        }
    }

    internal func hideHover() {
        hoverModel.showSpelling(for: nil)
        hoverModel.expandedSpelling = nil
        hoverPanel?.orderOut(nil)
        hoverPanel?.contentView = nil
        hoverPanel = nil
        hoverVisible = false
        keyboardOpenedHover = false
        listHovered = false
        monitoredListHover = nil
        if !iconVisible { stopMouseMonitoring() }
    }

    internal func hideAll(reason: String = "unspecified") {
        inlineWords.reset()
        hoverShowTask?.cancel()
        hoverHideTask?.cancel()
        monitoredIconHover = nil
        hideHover()
        hideIcon()
        hoverModel.reset()
        currentCaret = nil
        currentField = nil
        currentTargetApplication = nil
    }

    /// Right ⌥ tap: one ready rewrite per tone for the selection, or the sentence
    /// at the caret, shown next to the caret like the rephrase card. Tapping
    /// again closes it.
    public func showSuggestionsAtCaret() {
        inlineWords.reset()
        guard WritingModule.isEnabled else { return }
        if keyboardOpenedHover {
            hideHover()
            return
        }
        let caret = AccessibilityService.shared.prepareWritingTarget(AccessibilityService.shared.getCaretContext())
        let targetApp = AccessibilityService.shared.resolveTargetApp()
        guard AccessibilityService.shared.isPlainWritingTarget(caret) else {
            showPlainTextOnlyFeedback()
            return
        }
        guard caret.text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 3 else {
            NSSound.beep()
            return
        }
        currentTargetApplication = targetApp
        if FloatingPanelController.shared.isPresented { FloatingPanelController.shared.hide() }
        hideHover()
        mode = .selection
        hoverModel.displayMode = .tones
        hoverModel.badgeCount = nil
        hoverModel.cancelCheck()
        currentCaret = caret
        currentField = nil

        hoverModel.showSpelling(for: caret)
        let panel = makeHoverPanelIfNeeded()
        let size = CGSize(width: 360, height: 320)
        guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(caret.screenRect) }) ?? NSScreen.main ?? NSScreen.screens.first else { return }  // no screen (display reconfiguring): skip, don't crash
        let origin: CGPoint = FloatingPanelController.hasValidCaretOrigin(caret.screenRect)
            ? FloatingPanelController.panelOrigin(caretRect: caret.screenRect, panelSize: size, visibleFrame: screen.visibleFrame)
            : CGPoint(x: screen.visibleFrame.midX - size.width / 2, y: screen.visibleFrame.midY - size.height / 2)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.orderFrontRegardless()
        hoverVisible = true
        keyboardOpenedHover = true
        startMouseMonitoring()          // hover + click-outside while the list is up (icon may be hidden)
        hoverModel.load(text: caret.text, writingDraft: caret.writingDraft, retryTimedOut: true)
    }

    /// Typing (any key) closes the suggestion list unless the pointer is
    /// actively hovering inside the list, so Return/Esc aren't swallowed while
    /// the user types in the field below.
    public func dismissKeyboardOpenedSuggestions() {
        guard hoverVisible, keyboardOpenedHover || !listHovered else { return }
        hideHover()
    }

    // MARK: - Actions

    private func showPlainTextOnlyFeedback() {
        let editor = WritingEditor(bundleIdentifier: AccessibilityService.shared.resolveTargetApp()?.bundleIdentifier)
        FeedbackPill.shared.show(editor == .generic ? "Select plain text to rewrite" : "Couldn’t read the formatting in \(editor.name)",
                                 symbol: "textformat", tint: UI.writingAccent)
    }

    internal func openPopupFromIcon() {
        guard Date() > suppressTapUntil, !isDraggingIcon else { return }
        let liveCaret = AccessibilityService.shared.getCaretContext()
        if !liveCaret.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            hideAll()
            FloatingPanelController.shared.show(for: liveCaret)
            return
        }
        if let caret = currentCaret {
            hideAll()
            FloatingPanelController.shared.show(for: caret)
        } else {
            hideAll()
            FloatingPanelController.shared.show(for: liveCaret)
        }
    }

    internal func applyFix(_ issue: GrammarIssue) {
        guard hoverModel.refreshEngineIdentity() else {
            hideHover()
            return
        }
        let element = currentField?.element ?? AccessibilityService.shared.currentFocusedField()?.element
        guard let el = element else { return }

        let replaced = AccessibilityService.shared.replaceText(
            in: el,
            targetRange: CFRange(location: issue.rangeLocation, length: issue.rangeLength),
            replacementText: issue.corrected,
            isSelection: false,
            expectedText: issue.original
        )

        if replaced {
            HistoryStore.shared.add(
                originalText: issue.original,
                convertedText: issue.corrected,
                tone: .fixAndPolish,
                appName: AccessibilityService.shared.resolveTargetApp()?.localizedName
            )
        }

        hideHover()
        hoverModel.invalidateCheck()
        lastFieldText = ""
        fieldStableTicks = 0
    }

    internal func openPopupWithSuggestion(tone: TonePreset, suggestion: String) {
        guard hoverModel.refreshEngineIdentity() else {
            hideHover()
            return
        }
        let caret = currentCaret ?? AccessibilityService.shared.getCaretContext()
        let hasTrackedContext = currentCaret != nil || currentField != nil
        let targetApp = hasTrackedContext ? currentTargetApplication : AccessibilityService.shared.resolveTargetApp()
        hideAll()
        FloatingPanelController.shared.showWithSuggestion(caret: caret, tone: tone, suggestion: suggestion,
                                                          targetApp: targetApp)
    }

    /// Right ⌥ double-tap: Fix & Polish the selection (or the sentence at the
    /// caret) and replace it in place — only when the fix changes something.
    public func quickFixAtCaret() {
        guard WritingModule.isEnabled else { return }
        let log = Logger(subsystem: "com.uday.loki", category: "writing")
        // One fix at a time, and none right after a replace: Chromium/Slack
        // report a field's text late, so a second fix started meanwhile saw
        // the old text, passed the freshness check and pasted again — the
        // duplicate.
        guard Self.mayStartQuickFix(inFlight: quickFixInFlight || quickFixPastePending,
                                   lastReplacedAt: lastQuickFixReplaceAt, now: Date()) else {
            log.info("quick fix: ignored (one in flight or just replaced)")
            return
        }
        let service = AccessibilityService.shared
        let captured = service.getCaretContext()
        let targetApp = service.resolveTargetApp()
        let editor = WritingEditor(bundleIdentifier: targetApp?.bundleIdentifier)
        let appName = targetApp?.localizedName
        let app = appName ?? "?"
        let slackField = editor == .slack ? captured.element.flatMap { service.stringValue(of: $0) } : nil
        quickFixInFlight = true
        let caret = service.prepareWritingTarget(captured)
        func applySlackSpelling() -> Bool {
            guard var expected = slackField, NSWorkspace.shared.frontmostApplication?.processIdentifier == targetApp?.processIdentifier,
                  let element = captured.element, service.stringValue(of: element) == expected else { return false }
            let now = service.getCaretContext()
            guard now.element == element, now.text == captured.text, now.range.location == captured.range.location,
                  now.range.length == captured.range.length else { return false }
            let choices = SpellingSuggestions.automaticCorrections(in: caret, language: LanguagePreferences.shared.writingCode,
                vocabulary: PersonalizationProfile.current?.recognitionVocabulary() ?? [])
            // Work backwards so earlier word offsets stay valid. Each edit
            // verifies the entire expected field and the selected word's style.
            var applied = 0
            for (choice, word) in choices.reversed() {
                let range = CFRange(location: caret.range.location + choice.range.location, length: choice.range.length)
                guard service.replaceSlackWord(choice.word, with: word, in: element, range: range, fieldValue: expected) else { break }
                expected = (expected as NSString).replacingCharacters(in: NSRange(location: range.location, length: range.length), with: word)
                HistoryStore.shared.add(originalText: choice.word, convertedText: word, tone: .fixAndPolish, appName: targetApp?.localizedName)
                applied += 1
            }
            if applied > 0 {
                self.lastQuickFixReplaceAt = Date()
                log.info("quick fix: applied \(applied) verified Slack spelling corrections")
            }
            return applied > 0
        }
        guard AccessibilityService.shared.isPlainWritingTarget(caret) else {
            defer { quickFixInFlight = false }
            if !applySlackSpelling() {
                log.notice("quick fix: could not verify target formatting in \(app, privacy: .public)")
                showPlainTextOnlyFeedback()
            }
            return
        }
        let targetPID = targetApp?.processIdentifier
        log.info("quick fix: \(app, privacy: .public) \(caret.isSelection ? "selection" : "field (no selection)", privacy: .public), \(caret.text.count) chars, element \(caret.element == nil ? "none" : "found", privacy: .public)")
        guard caret.text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 3 else {
            quickFixInFlight = false
            log.notice("quick fix: too little text captured in \(app, privacy: .public)")
            NSSound.beep()
            return
        }
        hideAll()
        Task { @MainActor in
            defer { self.quickFixInFlight = false }
            let start = Date()
            do {
                var fixed: String
                do {
                fixed = try await WritingModule.withSuggestionTimeout {
                    let screenContext = await editor.rewriteContext()
                    try Task.checkCancellation()
                    let language = LanguagePreferences.shared.writingCode
                    func generate() async throws -> String {
                        if let draft = caret.writingDraft {
                            return try await draft.rewrite(tone: .fixAndPolish, language: language, context: screenContext)
                        }
                        let raw = try await MLXClient.shared.rephrase(text: caret.text, tone: .fixAndPolish, language: language,
                                                                      screenContext: screenContext, personalization: .writing)
                        return try await SuggestionsViewModel.finishGeneratedOutput(
                            raw, original: caret.text, tone: .fixAndPolish, language: language, screenContext: screenContext, logAs: "quick fix"
                        )
                    }
                    do {
                        return try await generate()
                    } catch {
                        guard editor == .slack else { throw error }
                        switch error {
                        case WritingOutputRejected.empty, WritingOutputRejected.instructions, WritingOutputRejected.meaning,
                             WritingOutputRejected.numbers, WritingOutputRejected.protectedText, is ProtectedTextChanged:
                            break
                        default:
                            throw error
                        }
                        // Re-run generation on the captured draft. Selection and paste
                        // verification happen once, after a correction passes its checks.
                        try Task.checkCancellation()
                        log.notice("quick fix: retrying Slack correction after validation rejected the first result")
                        return try await generate()
                    }
                }
                } catch {
                    // The model failed or timed out: the grammar rules' own fixes still apply.
                    guard !(error is CancellationError), caret.writingDraft == nil else { throw error }
                    let ruled = await GrammarRules.autoFixed(caret.text)
                    guard Self.isMeaningfulFix(ruled, of: caret.text) else { throw error }
                    log.info("quick fix: model gave no fix (\(error.localizedDescription, privacy: .public)); using grammar rules")
                    fixed = ruled
                }
                // Grammar rules check the fix (or the unchanged text) for what the model left.
                if caret.writingDraft == nil { fixed = await GrammarRules.autoFixed(fixed) }
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                guard Self.isMeaningfulFix(fixed, of: caret.text) else {
                    if !applySlackSpelling() { log.info("quick fix: no verified change (\(ms) ms)") }
                    return
                }
                // The rewrite took a moment: if the user kept typing or moved,
                // the range no longer holds this text — don't overwrite it.
                let now = AccessibilityService.shared.getCaretContext()
                guard now.element == captured.element, now.text == captured.text, now.range.location == captured.range.location,
                      now.range.length == captured.range.length else {
                    log.info("quick fix: text changed while fixing; left as is")
                    return
                }
                if caret.element == nil,
                   AccessibilityService.shared.resolveTargetApp()?.processIdentifier != targetPID {
                    log.info("quick fix: target app changed while fixing; left as is")
                    FeedbackPill.shared.show("Paste not sent", symbol: "exclamationmark", tint: UI.writingAccent)
                    return
                }
                let replaced: Bool
                if let el = caret.element {
                    replaced = AccessibilityService.shared.replaceText(
                        in: el,
                        targetRange: caret.range,
                        replacementText: fixed,
                        isSelection: caret.isSelection,
                        expectedText: caret.text, writingDraft: caret.writingDraft
                    )
                } else {
                    guard let targetApp, WritingEditor(bundleIdentifier: targetApp.bundleIdentifier) == .generic else {
                        FeedbackPill.shared.show("Paste not sent", symbol: "exclamationmark", tint: UI.writingAccent)
                        return
                    }
                    self.quickFixPastePending = true
                    AccessibilityService.shared.pasteViaClipboard(text: fixed, targetApp: targetApp) { outcome in
                        self.quickFixPastePending = false
                        guard outcome == .posted else {
                            FeedbackPill.shared.show("Paste not sent", symbol: "exclamationmark", tint: UI.writingAccent)
                            return
                        }
                        self.lastQuickFixReplaceAt = Date()
                        HistoryStore.shared.add(originalText: caret.text, convertedText: fixed, tone: .fixAndPolish,
                                                appName: appName)
                        log.info("quick fix: replaced \(caret.text.count) chars in \(ms) ms")
                    }
                    return
                }
                guard replaced else {
                    log.error("quick fix: edit not made in \(app, privacy: .public)")
                    FeedbackPill.shared.show(editor.refusedEditNotice, symbol: "exclamationmark", tint: UI.writingAccent)
                    return
                }
                self.lastQuickFixReplaceAt = Date()
                HistoryStore.shared.add(originalText: caret.text, convertedText: fixed, tone: .fixAndPolish,
                                        appName: appName)
                log.info("quick fix: replaced \(caret.text.count) chars in \(ms) ms")
            } catch {
                if error is WritingOutputRejected || error is ProtectedTextChanged || error is WritingSuggestionTimedOut {
                    if applySlackSpelling() { return }
                }
                log.error("quick fix failed in \(app, privacy: .public): \(error.localizedDescription, privacy: .public)")
                if case WritingOutputRejected.meaning = error {
                    FeedbackPill.shared.show("Couldn’t verify a correction", symbol: "text.magnifyingglass", tint: UI.writingAccent)
                }
                NSSound.beep()
            }
        }
    }

    private var quickFixInFlight = false
    private var quickFixPastePending = false
    private var lastQuickFixReplaceAt = Date.distantPast

    nonisolated static func mayStartQuickFix(inFlight: Bool, lastReplacedAt: Date, now: Date,
                                             cooldown: TimeInterval = 1.0) -> Bool {
        !inFlight && now.timeIntervalSince(lastReplacedAt) >= cooldown
    }

    /// A fix worth applying: says something, differs from the original beyond
    /// whitespace, and isn't the model answering instead of correcting.
    nonisolated static func isMeaningfulFix(_ fixed: String, of original: String) -> Bool {
        func normalized(_ s: String) -> String {
            s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        let a = normalized(fixed), b = normalized(original)
        guard SuggestionsViewModel.hasWritingChange(original: b, corrected: a) else { return false }
        return SpeechToTextService.isFaithfulCleanup(a, of: b)
    }

    internal func applyToneSuggestion(tone: TonePreset, suggestion: String) {
        guard hoverModel.refreshEngineIdentity() else {
            hideHover()
            return
        }
        let caret = currentCaret ?? AccessibilityService.shared.getCaretContext()
        let checked = SuggestionsViewModel.checkedSuggestion(suggestion, for: caret, tone: tone)
        guard let cleaned = checked,
              SuggestionsViewModel.hasWritingChange(original: caret.text, corrected: cleaned) else { return }

        let targetApp = currentTargetApplication
        let appName = targetApp?.localizedName
        hideAll()

        let replaced: Bool
        if let el = caret.element {
            replaced = AccessibilityService.shared.replaceText(
                in: el,
                targetRange: caret.range,
                replacementText: cleaned,
                isSelection: caret.isSelection,
                expectedText: caret.text, writingDraft: caret.writingDraft
            )
        } else {
            guard let targetApp, WritingEditor(bundleIdentifier: targetApp.bundleIdentifier) == .generic else {
                FeedbackPill.shared.show("Paste not sent", symbol: "exclamationmark", tint: UI.writingAccent)
                return
            }
            AccessibilityService.shared.pasteViaClipboard(text: cleaned, targetApp: targetApp) { outcome in
                guard outcome == .posted else {
                    FeedbackPill.shared.show("Paste not sent", symbol: "exclamationmark", tint: UI.writingAccent)
                    return
                }
                HistoryStore.shared.add(
                    originalText: caret.text,
                    convertedText: cleaned,
                    tone: tone,
                    appName: appName
                )
            }
            return
        }

        if replaced {
            HistoryStore.shared.add(
                originalText: caret.text,
                convertedText: cleaned,
                tone: tone,
                appName: appName
            )
        } else {
            FeedbackPill.shared.show(WritingEditor(bundleIdentifier: targetApp?.bundleIdentifier).refusedEditNotice, symbol: "exclamationmark", tint: UI.writingAccent)
        }
    }
}
