@preconcurrency import ApplicationServices
import AppKit
import Foundation
import os

@Observable
@MainActor
public final class WindowSnapService {
    public static let shared = WindowSnapService()

    private let defaults: UserDefaults
    private static let enabledKey = "windows.isEnabled"
    private static let directShortcutsKey = "windows.directShortcutsEnabled"
    private static let cycleSizesKey = "windows.cycleSizesOnRepeat"
    private static let windowGapKey = "windows.windowGap"
    private static let dragToSnapKey = "windows.dragToSnapEnabled"
    private static let dragModifierKey = "windows.dragSnapModifier"
    private static let feedbackPillKey = "windows.showFeedbackPill"

    public var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            defaults.set(isEnabled, forKey: Self.enabledKey)
            if !isEnabled {
                WindowSnapHUDController.shared.hide()
            }
            WindowDragSnapMonitor.shared.sync()
            HotkeyManager.shared.reload()
        }
    }

    public var directShortcutsEnabled: Bool {
        didSet {
            guard directShortcutsEnabled != oldValue else { return }
            defaults.set(directShortcutsEnabled, forKey: Self.directShortcutsKey)
            HotkeyManager.shared.reload()
        }
    }

    public var cycleSizesOnRepeat: Bool {
        didSet {
            defaults.set(cycleSizesOnRepeat, forKey: Self.cycleSizesKey)
        }
    }

    public var windowGap: Int {
        didSet {
            let clamped = WindowSnapMath.gapChoices.contains(windowGap) ? windowGap : 0
            if windowGap != clamped { windowGap = clamped; return }
            defaults.set(windowGap, forKey: Self.windowGapKey)
        }
    }

    public var dragToSnapEnabled: Bool {
        didSet {
            guard dragToSnapEnabled != oldValue else { return }
            defaults.set(dragToSnapEnabled, forKey: Self.dragToSnapKey)
            WindowDragSnapMonitor.shared.sync()
        }
    }

    public var dragSnapModifier: DragSnapModifier {
        didSet {
            defaults.set(dragSnapModifier.rawValue, forKey: Self.dragModifierKey)
        }
    }

    public var showFeedbackPill: Bool {
        didSet {
            defaults.set(showFeedbackPill, forKey: Self.feedbackPillKey)
        }
    }

    /// Rebindable per-layout shortcuts.
    public private(set) var combos: [WindowTileLayout: KeyCombo] = [:]
    public private(set) var unsetLayouts: Set<WindowTileLayout> = []
    public var registrationFailed: Set<WindowTileLayout> = []
    public var recordingLayout: WindowTileLayout?
    public var recordingMessage: String?
    public var isConfirmingResetAll: Bool = false

    /// Last applied layout (drives the physical WindowObject preview & repeated-press cycling).
    public private(set) var lastAppliedLayout: WindowTileLayout = .leftHalf
    public private(set) var lastSnappedAppName: String?
    private var lastSnappedWindowKey: String?
    private var lastSnapTimestamp: TimeInterval = 0

    /// Pre-snap original frames keyed by window identifier, capped at 64 entries (~4 KB max).
    private var preSnapFrames: [String: CGRect] = [:]
    private var preSnapOrder: [String] = []
    private var snappedFrames: [String: CGRect] = [:]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.isEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        self.directShortcutsEnabled = defaults.object(forKey: Self.directShortcutsKey) as? Bool ?? true
        self.cycleSizesOnRepeat = defaults.object(forKey: Self.cycleSizesKey) as? Bool ?? true
        let savedGap = defaults.object(forKey: Self.windowGapKey) as? Int ?? 0
        self.windowGap = WindowSnapMath.gapChoices.contains(savedGap) ? savedGap : 0
        self.dragToSnapEnabled = defaults.object(forKey: Self.dragToSnapKey) as? Bool ?? true
        self.dragSnapModifier = defaults.string(forKey: Self.dragModifierKey)
            .flatMap(DragSnapModifier.init(rawValue:)) ?? .none
        self.showFeedbackPill = defaults.object(forKey: Self.feedbackPillKey) as? Bool ?? true

        for layout in WindowTileLayout.allCases {
            let saved = Self.loadCombo(layout, from: defaults)
            combos[layout] = saved ?? layout.defaultCombo
            if defaults.bool(forKey: Self.unsetKey(layout)) {
                unsetLayouts.insert(layout)
            }
        }
    }

    public func start() {
        WindowDragSnapMonitor.shared.sync()
    }

    // MARK: - Shortcut Management

    private static func comboKey(_ layout: WindowTileLayout) -> String { "windows.shortcut.\(layout.rawValue)" }
    private static func unsetKey(_ layout: WindowTileLayout) -> String { "windows.shortcut.unset.\(layout.rawValue)" }

    private static func loadCombo(_ layout: WindowTileLayout, from defaults: UserDefaults) -> KeyCombo? {
        defaults.data(forKey: comboKey(layout)).flatMap { try? JSONDecoder().decode(KeyCombo.self, from: $0) }
    }

    public func isUnset(_ layout: WindowTileLayout) -> Bool {
        unsetLayouts.contains(layout)
    }

    public func combo(_ layout: WindowTileLayout) -> KeyCombo {
        combos[layout] ?? layout.defaultCombo
    }

    public func activeCombo(_ layout: WindowTileLayout) -> KeyCombo? {
        guard isEnabled, directShortcutsEnabled, !unsetLayouts.contains(layout) else { return nil }
        return combo(layout)
    }

    public func display(_ layout: WindowTileLayout) -> String {
        unsetLayouts.contains(layout) ? "Not set" : combo(layout).display
    }

    public func isDefault(_ layout: WindowTileLayout) -> Bool {
        !unsetLayouts.contains(layout) && combo(layout) == layout.defaultCombo
    }

    public func conflict(for candidate: KeyCombo, excluding layout: WindowTileLayout) -> String? {
        if let coreConflict = ShortcutAction.allCases.first(where: {
            !ShortcutStore.shared.isUnset($0)
                && ShortcutStore.shared.combo($0).keyCode == candidate.keyCode
                && ShortcutStore.shared.combo($0).modifiers == candidate.modifiers
        }) {
            return coreConflict.title
        }
        if let otherLayout = WindowTileLayout.allCases.first(where: {
            $0 != layout
                && !unsetLayouts.contains($0)
                && self.combo($0).keyCode == candidate.keyCode
                && self.combo($0).modifiers == candidate.modifiers
        }) {
            return otherLayout.title
        }
        return nil
    }

    public func setShortcut(_ newCombo: KeyCombo, for layout: WindowTileLayout) {
        unsetLayouts.remove(layout)
        defaults.removeObject(forKey: Self.unsetKey(layout))
        combos[layout] = newCombo
        if newCombo == layout.defaultCombo {
            defaults.removeObject(forKey: Self.comboKey(layout))
        } else if let data = try? JSONEncoder().encode(newCombo) {
            defaults.set(data, forKey: Self.comboKey(layout))
        }
        HotkeyManager.shared.reload()
    }

    public func clearShortcut(_ layout: WindowTileLayout) {
        unsetLayouts.insert(layout)
        defaults.set(true, forKey: Self.unsetKey(layout))
        HotkeyManager.shared.reload()
    }

    public func resetShortcut(_ layout: WindowTileLayout) {
        unsetLayouts.remove(layout)
        defaults.removeObject(forKey: Self.unsetKey(layout))
        combos[layout] = layout.defaultCombo
        defaults.removeObject(forKey: Self.comboKey(layout))
        HotkeyManager.shared.reload()
    }

    public func resetAllShortcuts() {
        for layout in WindowTileLayout.allCases {
            unsetLayouts.remove(layout)
            defaults.removeObject(forKey: Self.unsetKey(layout))
            combos[layout] = layout.defaultCombo
            defaults.removeObject(forKey: Self.comboKey(layout))
        }
        HotkeyManager.shared.reload()
    }

    // MARK: - Snap Execution

    /// Applies `layout` to the focused window of `preferredPID` (or the frontmost active app).
    @discardableResult
    public func snap(
        _ requestedLayout: WindowTileLayout,
        preferredPID: pid_t? = nil,
        allowTargetFallback: Bool = true,
        allowCycling: Bool = true,
        announce: Bool = true
    ) -> Bool {
        guard isEnabled else { return false }
        guard AccessibilityService.shared.checkAccessibilityPermissions(promptIfNeeded: true) else {
            return false
        }

        guard let target = resolveFocusedWindow(preferredPID: preferredPID, allowFallback: allowTargetFallback) else {
            return false
        }
        return snap(requestedLayout, target: target, allowCycling: allowCycling, announce: announce)
    }

    func snapDraggedWindow(
        _ layout: WindowTileLayout,
        windowElement: AXUIElement,
        pid: pid_t,
        on screen: NSScreen,
        confirmingMoveFrom initialFrame: CGRect?
    ) {
        guard isEnabled, AXIsProcessTrusted() else { return }
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.25)
        guard let target = resolveWindow(windowElement, in: appElement, pid: pid) else { return }
        if let initialFrame, !WindowSnapMath.movedWithoutResizing(from: initialFrame, to: target.quartzFrame) {
            return
        }
        _ = snap(layout, target: target, preferredScreen: screen, allowCycling: false, announce: true)
    }

    private func snap(
        _ requestedLayout: WindowTileLayout,
        target: ResolvedWindow,
        preferredScreen: NSScreen? = nil,
        allowCycling: Bool,
        announce: Bool
    ) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        let sameWindowAndRecent = (target.windowKey == lastSnappedWindowKey) && (now - lastSnapTimestamp <= 2.5)
        let effectiveLayout: WindowTileLayout
        if allowCycling && cycleSizesOnRepeat {
            effectiveLayout = WindowSnapMath.nextCycledLayout(
                requested: requestedLayout,
                lastApplied: lastAppliedLayout,
                sameWindowAndRecent: sameWindowAndRecent
            )
        } else {
            effectiveLayout = requestedLayout
        }

        let screens = NSScreen.screens
        guard let primaryScreen = screens.first else { return false }
        let primaryHeight = primaryScreen.frame.height
        let currentAppKit = WindowSnapMath.quartzToAppKit(target.quartzFrame, primaryScreenHeight: primaryHeight)
        let currentScreen = screenContaining(appKitRect: currentAppKit, screens: screens) ?? NSScreen.main ?? primaryScreen

        // Save the original frame only after the requested geometry is verified.
        let shouldSavePreSnapFrame: Bool
        if effectiveLayout != .restore {
            shouldSavePreSnapFrame = snappedFrames[target.windowKey]
                .map { !framesRoughlyEqual($0, currentAppKit, tolerance: 12) } ?? true
        } else {
            shouldSavePreSnapFrame = false
        }

        let destinationAppKit: CGRect
        switch effectiveLayout {
        case .restore:
            guard let restored = preSnapFrames[target.windowKey] else {
                if announce && showFeedbackPill {
                    FeedbackPill.shared.show("Nothing to restore", symbol: "arrow.uturn.backward.square", tint: UI.windowsAccent)
                }
                return false
            }
            destinationAppKit = restored

        case .nextDisplay, .previousDisplay:
            guard let targetScreen = adjacentScreen(from: currentScreen, direction: effectiveLayout == .nextDisplay ? 1 : -1, screens: screens) else {
                if announce && showFeedbackPill {
                    FeedbackPill.shared.show("Single display active", symbol: "display", tint: UI.windowsAccent)
                }
                return false
            }
            destinationAppKit = mapFrameAcrossDisplays(
                currentFrame: currentAppKit,
                fromVisible: currentScreen.visibleFrame,
                toVisible: targetScreen.visibleFrame
            )

        default:
            destinationAppKit = WindowSnapMath.targetAppKitFrame(
                for: effectiveLayout,
                in: (preferredScreen ?? currentScreen).visibleFrame,
                currentFrame: currentAppKit,
                gap: CGFloat(windowGap)
            )
        }

        let destinationQuartz = WindowSnapMath.appKitToQuartz(destinationAppKit, primaryScreenHeight: primaryHeight)
        guard let actualQuartz = applyQuartzFrame(
            destinationQuartz,
            currentFrame: target.quartzFrame,
            to: target.windowElement,
            appElement: target.appElement
        ) else {
            return false
        }
        let actualAppKit = WindowSnapMath.quartzToAppKit(actualQuartz, primaryScreenHeight: primaryHeight)
        if shouldSavePreSnapFrame {
            savePreSnapFrame(currentAppKit, forKey: target.windowKey)
        }
        if effectiveLayout == .restore {
            snappedFrames.removeValue(forKey: target.windowKey)
        } else {
            snappedFrames[target.windowKey] = actualAppKit
        }
        lastAppliedLayout = effectiveLayout
        lastSnappedAppName = target.appName
        lastSnappedWindowKey = target.windowKey
        lastSnapTimestamp = now
        if announce && showFeedbackPill {
            FeedbackPill.shared.show(effectiveLayout.title, symbol: effectiveLayout.symbolName, tint: UI.windowsAccent)
        }
        return true
    }

    // MARK: - AX Window Resolution & Frame Setter

    private struct ResolvedWindow {
        let pid: pid_t
        let appName: String
        let appElement: AXUIElement
        let windowElement: AXUIElement
        let windowKey: String
        let quartzFrame: CGRect
    }

    /// A layout chosen for this app must never move an unrelated window.
    nonisolated static func targetCandidates(preferredPID: pid_t?, allowFallback: Bool, fallback: () -> [pid_t?]) -> [pid_t] {
        var candidates = preferredPID.map { [$0] } ?? []
        if allowFallback {
            for case let pid? in fallback() where !candidates.contains(pid) {
                candidates.append(pid)
            }
        }
        return candidates
    }

    private func resolveFocusedWindow(preferredPID: pid_t?, allowFallback: Bool) -> ResolvedWindow? {
        let candidatePIDs = Self.targetCandidates(preferredPID: preferredPID, allowFallback: allowFallback) {
            [NSWorkspace.shared.frontmostApplication?.processIdentifier, AccessibilityService.shared.resolveTargetApp()?.processIdentifier]
        }

        for pid in candidatePIDs {
            let appElement = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appElement, 0.25)

            var windowRef: CFTypeRef?
            var err = AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &windowRef)
            if err != .success || windowRef == nil {
                err = AXUIElementCopyAttributeValue(appElement, kAXMainWindowAttribute as CFString, &windowRef)
            }
            if (err != .success || windowRef == nil),
               let windows = copyWindowList(from: appElement) {
                windowRef = windows.first
            }

            guard let rawWindow = windowRef,
                  CFGetTypeID(rawWindow) == AXUIElementGetTypeID() else {
                continue
            }
            let windowElement = unsafeDowncast(rawWindow, to: AXUIElement.self)
            if let target = resolveWindow(windowElement, in: appElement, pid: pid) {
                return target
            }
        }
        return nil
    }

    private func resolveWindow(_ windowElement: AXUIElement, in appElement: AXUIElement, pid: pid_t) -> ResolvedWindow? {
        guard !Self.isWindowMinimized(windowElement), let quartzFrame = readQuartzFrame(of: windowElement) else { return nil }
        return ResolvedWindow(
            pid: pid,
            appName: NSRunningApplication(processIdentifier: pid)?.localizedName ?? "App",
            appElement: appElement,
            windowElement: windowElement,
            windowKey: makeWindowKey(pid: pid, windowElement: windowElement),
            quartzFrame: quartzFrame
        )
    }

    private static func isWindowMinimized(_ windowElement: AXUIElement) -> Bool {
        var minRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(windowElement, kAXMinimizedAttribute as CFString, &minRef) == .success,
           let isMin = minRef as? Bool {
            return isMin
        }
        return false
    }

    private func copyWindowList(from appElement: AXUIElement) -> [AXUIElement]? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &value) == .success,
              let array = value as? [AXUIElement] else {
            return nil
        }
        return array.filter { win in
            if Self.isWindowMinimized(win) { return false }
            var subroleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(win, kAXSubroleAttribute as CFString, &subroleRef) == .success,
               let subrole = subroleRef as? String {
                return subrole == (kAXStandardWindowSubrole as String)
            }
            return true
        }
    }

    public func readQuartzFrame(of windowElement: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(windowElement, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(windowElement, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef, let sizeVal = sizeRef,
              CFGetTypeID(posVal) == AXValueGetTypeID(),
              CFGetTypeID(sizeVal) == AXValueGetTypeID() else {
            return nil
        }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(posVal, to: AXValue.self), .cgPoint, &point),
              AXValueGetValue(unsafeDowncast(sizeVal, to: AXValue.self), .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: point, size: size)
    }

    /// Rectangle frame setter that refuses incomplete geometry and returns the
    /// observed frame only when the requested position and size were applied.
    private func applyQuartzFrame(
        _ rect: CGRect,
        currentFrame: CGRect,
        to windowElement: AXUIElement,
        appElement: AXUIElement
    ) -> CGRect? {
        var posSettable: DarwinBoolean = false
        var sizeSettable: DarwinBoolean = false
        let posStatus = AXUIElementIsAttributeSettable(windowElement, kAXPositionAttribute as CFString, &posSettable)
        let sizeStatus = AXUIElementIsAttributeSettable(windowElement, kAXSizeAttribute as CFString, &sizeSettable)
        guard posStatus == .success else { return nil }
        let canResize = sizeStatus == .success && sizeSettable.boolValue
        guard Self.geometryCanBeApplied(
            currentFrame: currentFrame,
            requestedFrame: rect,
            positionSettable: posSettable.boolValue,
            sizeSettable: canResize
        ) else { return nil }

        // Temporarily suspend AXEnhancedUserInterface during resize if enabled.
        var enhancedRef: CFTypeRef?
        let hadEnhancedUI: Bool = {
            guard AXUIElementCopyAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, &enhancedRef) == .success,
                  let boolVal = enhancedRef as? Bool else { return false }
            return boolVal
        }()
        if hadEnhancedUI {
            AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
        }
        defer {
            if hadEnhancedUI {
                AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            }
        }

        var origin = rect.origin
        var size = rect.size
        guard let posAX = AXValueCreate(.cgPoint, &origin),
              let sizeAX = AXValueCreate(.cgSize, &size) else { return nil }

        // Keep the fast position → size path, retrying after a readback only
        // when clamping or a display transition changed the requested frame.
        _ = AXUIElementSetAttributeValue(windowElement, kAXPositionAttribute as CFString, posAX)
        if canResize {
            _ = AXUIElementSetAttributeValue(windowElement, kAXSizeAttribute as CFString, sizeAX)
            if let actual = Self.verifiedFrame(readQuartzFrame(of: windowElement), for: rect) {
                return actual
            }
            _ = AXUIElementSetAttributeValue(windowElement, kAXPositionAttribute as CFString, posAX)
            _ = AXUIElementSetAttributeValue(windowElement, kAXSizeAttribute as CFString, sizeAX)
        }
        return Self.verifiedFrame(readQuartzFrame(of: windowElement), for: rect)
    }

    static func verifiedFrame(_ actual: CGRect?, for requested: CGRect) -> CGRect? {
        guard let actual, isUsableFrame(actual), isUsableFrame(requested), framesMatch(actual, requested) else { return nil }
        return actual
    }

    /// A fixed-size window can move only when its current dimensions already
    /// satisfy the layout.
    static func geometryCanBeApplied(
        currentFrame: CGRect,
        requestedFrame: CGRect,
        positionSettable: Bool,
        sizeSettable: Bool
    ) -> Bool {
        guard positionSettable, isUsableFrame(currentFrame), isUsableFrame(requestedFrame),
              sizeSettable || !sizeDiffers(currentFrame.size, requestedFrame.size) else { return false }
        return true
    }

    private static func isUsableFrame(_ frame: CGRect) -> Bool {
        !frame.isInfinite && frame.origin.x.isFinite && frame.origin.y.isFinite
            && frame.size.width.isFinite && frame.size.height.isFinite
            && frame.size.width > 0 && frame.size.height > 0
    }

    private static func sizeDiffers(_ lhs: CGSize, _ rhs: CGSize) -> Bool {
        abs(lhs.width - rhs.width) > 2 || abs(lhs.height - rhs.height) > 2
    }

    private static func framesMatch(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        !sizeDiffers(lhs.size, rhs.size)
            && abs(lhs.origin.x - rhs.origin.x) <= 2
            && abs(lhs.origin.y - rhs.origin.y) <= 2
    }

    private func makeWindowKey(pid: pid_t, windowElement: AXUIElement) -> String {
        let hash = CFHash(windowElement)
        return "\(pid):\(hash)"
    }

    private func savePreSnapFrame(_ frame: CGRect, forKey key: String) {
        if preSnapFrames[key] == nil {
            preSnapOrder.append(key)
            if preSnapOrder.count > 64, let oldest = preSnapOrder.first {
                preSnapOrder.removeFirst()
                preSnapFrames.removeValue(forKey: oldest)
                snappedFrames.removeValue(forKey: oldest)
            }
        }
        preSnapFrames[key] = frame
    }

    private func framesRoughlyEqual(_ a: CGRect, _ b: CGRect, tolerance: CGFloat) -> Bool {
        abs(a.origin.x - b.origin.x) <= tolerance
            && abs(a.origin.y - b.origin.y) <= tolerance
            && abs(a.width - b.width) <= tolerance
            && abs(a.height - b.height) <= tolerance
    }

    private func screenContaining(appKitRect: CGRect, screens: [NSScreen]) -> NSScreen? {
        let center = CGPoint(x: appKitRect.midX, y: appKitRect.midY)
        if let match = screens.first(where: { $0.frame.contains(center) }) {
            return match
        }
        return screens.max(by: {
            $0.frame.intersection(appKitRect).width * $0.frame.intersection(appKitRect).height
                < $1.frame.intersection(appKitRect).width * $1.frame.intersection(appKitRect).height
        })
    }

    private func adjacentScreen(from current: NSScreen, direction: Int, screens: [NSScreen]) -> NSScreen? {
        guard screens.count > 1 else { return nil }
        let sorted = screens.sorted {
            if abs($0.frame.minX - $1.frame.minX) > 1 {
                return $0.frame.minX < $1.frame.minX
            }
            return $0.frame.minY < $1.frame.minY
        }
        guard let idx = sorted.firstIndex(of: current) else { return sorted.first }
        let nextIdx = (idx + direction + sorted.count) % sorted.count
        return sorted[nextIdx]
    }

    private func mapFrameAcrossDisplays(currentFrame: CGRect, fromVisible: CGRect, toVisible: CGRect) -> CGRect {
        let relX = (currentFrame.minX - fromVisible.minX) / max(1, fromVisible.width)
        let relY = (currentFrame.minY - fromVisible.minY) / max(1, fromVisible.height)
        let relW = min(1.0, currentFrame.width / max(1, fromVisible.width))
        let relH = min(1.0, currentFrame.height / max(1, fromVisible.height))

        let w = round(max(200, relW * toVisible.width))
        let h = round(max(150, relH * toVisible.height))
        let x = round(max(toVisible.minX, min(toVisible.maxX - w, toVisible.minX + relX * toVisible.width)))
        let y = round(max(toVisible.minY, min(toVisible.maxY - h, toVisible.minY + relY * toVisible.height)))
        return CGRect(x: x, y: y, width: w, height: h)
    }
}
