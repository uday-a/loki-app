import AppKit
import Carbon
import Foundation

/// Categories of window layouts shown in the HUD and on the Windows module page.
public enum WindowLayoutGroup: String, CaseIterable, Identifiable, Sendable {
    case halves = "Halves"
    case sizing = "Sizing and center"
    case quarters = "Quarters"
    case thirds = "Thirds"
    case displays = "Displays"

    public var id: String { rawValue }
    public var title: String { rawValue }

    public var icon: String {
        switch self {
        case .halves: return "rectangle.split.2x1"
        case .sizing: return "rectangle.center.inset.filled"
        case .quarters: return "square.grid.2x2"
        case .thirds: return "rectangle.split.3x1"
        case .displays: return "display.2"
        }
    }
}

/// Every window arrangement supported by Loki's Windows module (Rectangle + Mosaic).
public enum WindowTileLayout: String, CaseIterable, Identifiable, Codable, Sendable {
    // Halves
    case leftHalf
    case rightHalf
    case topHalf
    case bottomHalf

    // Sizing & Center
    case maximize
    case almostMaximize
    case center
    case restore

    // Quarters
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight

    // Thirds
    case firstThird
    case centerThird
    case lastThird
    case firstTwoThirds
    case lastTwoThirds

    // Multi-Monitor
    case nextDisplay
    case previousDisplay

    public var id: String { rawValue }

    public var group: WindowLayoutGroup {
        switch self {
        case .leftHalf, .rightHalf, .topHalf, .bottomHalf:
            return .halves
        case .maximize, .almostMaximize, .center, .restore:
            return .sizing
        case .topLeft, .topRight, .bottomLeft, .bottomRight:
            return .quarters
        case .firstThird, .centerThird, .lastThird, .firstTwoThirds, .lastTwoThirds:
            return .thirds
        case .nextDisplay, .previousDisplay:
            return .displays
        }
    }

    public static func layouts(in group: WindowLayoutGroup) -> [WindowTileLayout] {
        allCases.filter { $0.group == group }
    }

    public var title: String {
        switch self {
        case .leftHalf: return "Left half"
        case .rightHalf: return "Right half"
        case .topHalf: return "Top half"
        case .bottomHalf: return "Bottom half"
        case .maximize: return "Maximize"
        case .almostMaximize: return "Almost maximize"
        case .center: return "Center"
        case .restore: return "Restore"
        case .topLeft: return "Top left"
        case .topRight: return "Top right"
        case .bottomLeft: return "Bottom left"
        case .bottomRight: return "Bottom right"
        case .firstThird: return "Left third"
        case .centerThird: return "Center third"
        case .lastThird: return "Right third"
        case .firstTwoThirds: return "Left two-thirds"
        case .lastTwoThirds: return "Right two-thirds"
        case .nextDisplay: return "Next display"
        case .previousDisplay: return "Previous display"
        }
    }

    /// Concise label for the compact 5-column row in the floating HUD so tiles never truncate.
    public var hudTitle: String {
        switch self {
        case .firstThird: return "Left 1/3"
        case .centerThird: return "Center 1/3"
        case .lastThird: return "Right 1/3"
        case .firstTwoThirds: return "Left 2/3"
        case .lastTwoThirds: return "Right 2/3"
        default: return title
        }
    }

    public var symbolName: String {
        switch self {
        case .leftHalf: return "rectangle.lefthalf.inset.filled"
        case .rightHalf: return "rectangle.righthalf.inset.filled"
        case .topHalf: return "rectangle.tophalf.inset.filled"
        case .bottomHalf: return "rectangle.bottomhalf.inset.filled"
        case .maximize: return "rectangle.inset.filled"
        case .almostMaximize: return "macwindow"
        case .center: return "rectangle.center.inset.filled"
        case .restore: return "arrow.uturn.backward.square"
        case .topLeft: return "rectangle.inset.topleft.filled"
        case .topRight: return "rectangle.inset.topright.filled"
        case .bottomLeft: return "rectangle.inset.bottomleft.filled"
        case .bottomRight: return "rectangle.inset.bottomright.filled"
        case .firstThird: return "rectangle.leadingthird.inset.filled"
        case .centerThird: return "rectangle.split.3x1"
        case .lastThird: return "rectangle.trailingthird.inset.filled"
        case .firstTwoThirds: return "sidebar.left"
        case .lastTwoThirds: return "sidebar.right"
        case .nextDisplay: return "display.2"
        case .previousDisplay: return "display"
        }
    }

    /// Normalized top-left `(0,0)` to bottom-right `(1,1)` footprint within the screen's visible frame.
    /// Used both to compute the target window frame and to draw the miniature visual tile preview.
    public var unitRect: CGRect {
        switch self {
        case .leftHalf:
            return CGRect(x: 0.0, y: 0.0, width: 0.5, height: 1.0)
        case .rightHalf:
            return CGRect(x: 0.5, y: 0.0, width: 0.5, height: 1.0)
        case .topHalf:
            return CGRect(x: 0.0, y: 0.0, width: 1.0, height: 0.5)
        case .bottomHalf:
            return CGRect(x: 0.0, y: 0.5, width: 1.0, height: 0.5)
        case .maximize:
            return CGRect(x: 0.0, y: 0.0, width: 1.0, height: 1.0)
        case .almostMaximize:
            return CGRect(x: 0.05, y: 0.05, width: 0.90, height: 0.90)
        case .center:
            return CGRect(x: 0.15, y: 0.12, width: 0.70, height: 0.76)
        case .restore:
            return CGRect(x: 0.18, y: 0.18, width: 0.64, height: 0.64)
        case .topLeft:
            return CGRect(x: 0.0, y: 0.0, width: 0.5, height: 0.5)
        case .topRight:
            return CGRect(x: 0.5, y: 0.0, width: 0.5, height: 0.5)
        case .bottomLeft:
            return CGRect(x: 0.0, y: 0.5, width: 0.5, height: 0.5)
        case .bottomRight:
            return CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
        case .firstThird:
            return CGRect(x: 0.0, y: 0.0, width: 1.0 / 3.0, height: 1.0)
        case .centerThird:
            return CGRect(x: 1.0 / 3.0, y: 0.0, width: 1.0 / 3.0, height: 1.0)
        case .lastThird:
            return CGRect(x: 2.0 / 3.0, y: 0.0, width: 1.0 / 3.0, height: 1.0)
        case .firstTwoThirds:
            return CGRect(x: 0.0, y: 0.0, width: 2.0 / 3.0, height: 1.0)
        case .lastTwoThirds:
            return CGRect(x: 1.0 / 3.0, y: 0.0, width: 2.0 / 3.0, height: 1.0)
        case .nextDisplay:
            return CGRect(x: 0.55, y: 0.15, width: 0.40, height: 0.70)
        case .previousDisplay:
            return CGRect(x: 0.05, y: 0.15, width: 0.40, height: 0.70)
        }
    }

    /// Single-key shortcut while the Mosaic-style Window Picker HUD (`⌥W`) is open.
    public var hudKeyLabel: String {
        switch self {
        case .leftHalf: return "←"
        case .rightHalf: return "→"
        case .topHalf: return "↑"
        case .bottomHalf: return "↓"
        case .maximize: return "↩"
        case .almostMaximize: return "A"
        case .center: return "C"
        case .restore: return "⌫"
        case .topLeft: return "1"
        case .topRight: return "2"
        case .bottomLeft: return "3"
        case .bottomRight: return "4"
        case .firstThird: return "5"
        case .centerThird: return "6"
        case .lastThird: return "7"
        case .firstTwoThirds: return "8"
        case .lastTwoThirds: return "9"
        case .nextDisplay: return "]"
        case .previousDisplay: return "["
        }
    }

    /// Default Rectangle-style direct global shortcut (`⌃⌥` + key).
    public var defaultCombo: KeyCombo {
        let ctrlOpt = UInt32(controlKey | optionKey)
        let ctrlOptCmd = UInt32(controlKey | optionKey | cmdKey)
        switch self {
        case .leftHalf:
            return KeyCombo(keyCode: 123, modifiers: ctrlOpt, key: "←")
        case .rightHalf:
            return KeyCombo(keyCode: 124, modifiers: ctrlOpt, key: "→")
        case .topHalf:
            return KeyCombo(keyCode: 126, modifiers: ctrlOpt, key: "↑")
        case .bottomHalf:
            return KeyCombo(keyCode: 125, modifiers: ctrlOpt, key: "↓")
        case .maximize:
            return KeyCombo(keyCode: 36, modifiers: ctrlOpt, key: "↩")
        case .almostMaximize:
            return KeyCombo(keyCode: 0, modifiers: ctrlOpt, key: "A")
        case .center:
            return KeyCombo(keyCode: 8, modifiers: ctrlOpt, key: "C")
        case .restore:
            return KeyCombo(keyCode: 51, modifiers: ctrlOpt, key: "⌫")
        case .topLeft:
            return KeyCombo(keyCode: 32, modifiers: ctrlOpt, key: "U")
        case .topRight:
            return KeyCombo(keyCode: 34, modifiers: ctrlOpt, key: "I")
        case .bottomLeft:
            return KeyCombo(keyCode: 38, modifiers: ctrlOpt, key: "J")
        case .bottomRight:
            return KeyCombo(keyCode: 40, modifiers: ctrlOpt, key: "K")
        case .firstThird:
            return KeyCombo(keyCode: 2, modifiers: ctrlOpt, key: "D")
        case .centerThird:
            return KeyCombo(keyCode: 3, modifiers: ctrlOpt, key: "F")
        case .lastThird:
            return KeyCombo(keyCode: 5, modifiers: ctrlOpt, key: "G")
        case .firstTwoThirds:
            return KeyCombo(keyCode: 14, modifiers: ctrlOpt, key: "E")
        case .lastTwoThirds:
            return KeyCombo(keyCode: 17, modifiers: ctrlOpt, key: "T")
        case .nextDisplay:
            return KeyCombo(keyCode: 124, modifiers: ctrlOptCmd, key: "→")
        case .previousDisplay:
            return KeyCombo(keyCode: 123, modifiers: ctrlOptCmd, key: "←")
        }
    }

    /// Carbon hotKey ID in the `101...118` range so it never collides with core `ShortcutAction` IDs.
    public var hotKeyID: UInt32 {
        let index = Self.allCases.firstIndex(of: self) ?? 0
        return UInt32(101 + index)
    }

    public static func from(hotKeyID: UInt32) -> WindowTileLayout? {
        let index = Int(hotKeyID) - 101
        guard allCases.indices.contains(index) else { return nil }
        return allCases[index]
    }
}

/// Optional modifier key required while dragging a window to snap it to screen edges.
public enum DragSnapModifier: String, CaseIterable, Identifiable, Codable, Sendable {
    case none = "none"
    case option = "option"
    case control = "control"
    case command = "command"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .none: return "No key needed"
        case .option: return "Hold ⌥"
        case .control: return "Hold ⌃"
        case .command: return "Hold ⌘"
        }
    }

    public func matches(_ flags: NSEvent.ModifierFlags) -> Bool {
        switch self {
        case .none: return true
        case .option: return flags.contains(.option)
        case .control: return flags.contains(.control)
        case .command: return flags.contains(.command)
        }
    }
}

/// Pure, unit-testable coordinate math, gap application, repeated-press cycling,
/// and drag-edge hit-testing for the Windows module.
public enum WindowSnapMath {
    public static let gapChoices: [Int] = [0, 4, 8, 12]

    /// Converts an AppKit frame (bottom-left origin on primary screen) to Quartz
    /// screen coordinates (top-left origin on primary screen, used by Accessibility).
    public static func appKitToQuartz(_ appKitRect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        let quartzY = primaryScreenHeight - appKitRect.origin.y - appKitRect.height
        return CGRect(
            x: appKitRect.origin.x,
            y: quartzY,
            width: appKitRect.width,
            height: appKitRect.height
        )
    }

    /// Converts a Quartz frame (top-left origin on primary screen) to AppKit
    /// screen coordinates (bottom-left origin on primary screen).
    public static func quartzToAppKit(_ quartzRect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        let appKitY = primaryScreenHeight - quartzRect.origin.y - quartzRect.height
        return CGRect(
            x: quartzRect.origin.x,
            y: appKitY,
            width: quartzRect.width,
            height: quartzRect.height
        )
    }

    static func movedWithoutResizing(from initial: CGRect, to current: CGRect?) -> Bool {
        guard let current else { return false }
        return hypot(current.minX - initial.minX, current.minY - initial.minY) >= 2.5
            && abs(current.width - initial.width) <= 2
            && abs(current.height - initial.height) <= 2
    }

    /// Computes the target AppKit frame inside `visibleFrame` (which already excludes
    /// the menu bar and Dock), applying outer margins (`gap`) and interior split seams
    /// (`gap / 2` per side so two adjacent tiles have `gap` between them).
    public static func targetAppKitFrame(
        for layout: WindowTileLayout,
        in visibleFrame: CGRect,
        currentFrame: CGRect? = nil,
        gap: CGFloat = 0
    ) -> CGRect {
        let clampedGap = max(0, min(gap, 32))

        if layout == .center, let current = currentFrame,
           current.width > 80, current.height > 80,
           current.width <= visibleFrame.width, current.height <= visibleFrame.height {
            let x = round(visibleFrame.minX + (visibleFrame.width - current.width) / 2.0)
            let y = round(visibleFrame.minY + (visibleFrame.height - current.height) / 2.0)
            return CGRect(x: x, y: y, width: round(current.width), height: round(current.height))
        }

        let unit = layout.unitRect
        // Convert top-down unit Y into AppKit bottom-up coordinates inside visibleFrame:
        let rawX = visibleFrame.minX + unit.minX * visibleFrame.width
        let rawY = visibleFrame.minY + (1.0 - unit.maxY) * visibleFrame.height
        let rawW = unit.width * visibleFrame.width
        let rawH = unit.height * visibleFrame.height

        guard clampedGap > 0, layout != .center, layout != .almostMaximize else {
            // Round edges, not sizes: neighbouring tiles then share an edge exactly
            // (an odd-sized screen gave two 517 pt halves of 1033, a 1 pt overlap).
            let x = round(rawX), y = round(rawY)
            return CGRect(
                x: x,
                y: y,
                width: max(120, round(rawX + rawW) - x),
                height: max(100, round(rawY + rawH) - y)
            )
        }

        let eps: CGFloat = 0.001
        let touchesLeft = unit.minX <= eps
        let touchesRight = abs(unit.maxX - 1.0) <= eps
        let touchesTop = unit.minY <= eps
        let touchesBottom = abs(unit.maxY - 1.0) <= eps

        let leftInset = touchesLeft ? clampedGap : (clampedGap / 2.0)
        let rightInset = touchesRight ? clampedGap : (clampedGap / 2.0)
        let topInset = touchesTop ? clampedGap : (clampedGap / 2.0)
        let bottomInset = touchesBottom ? clampedGap : (clampedGap / 2.0)

        let x = round(rawX + leftInset)
        let y = round(rawY + bottomInset)
        let w = max(120, round(rawX + rawW - rightInset) - x)
        let h = max(100, round(rawY + rawH - topInset) - y)

        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// Rectangle-style repeated-press cycling: pressing Left Half repeatedly cycles
    /// `1/2 → 2/3 → 1/3 → 1/2`, and Right Half cycles `1/2 → 2/3 → 1/3 → 1/2`.
    public static func nextCycledLayout(
        requested: WindowTileLayout,
        lastApplied: WindowTileLayout?,
        sameWindowAndRecent: Bool
    ) -> WindowTileLayout {
        guard sameWindowAndRecent, let lastApplied else { return requested }
        switch requested {
        case .leftHalf:
            switch lastApplied {
            case .leftHalf: return .firstTwoThirds
            case .firstTwoThirds: return .firstThird
            case .firstThird: return .leftHalf
            default: return .leftHalf
            }
        case .rightHalf:
            switch lastApplied {
            case .rightHalf: return .lastTwoThirds
            case .lastTwoThirds: return .lastThird
            case .lastThird: return .rightHalf
            default: return .rightHalf
            }
        case .maximize:
            switch lastApplied {
            case .maximize: return .almostMaximize
            case .almostMaximize: return .maximize
            default: return .maximize
            }
        default:
            return requested
        }
    }

    /// Resolves which screen-edge / corner snap zone a dragged cursor is in.
    /// - Corners (`cornerSize` = 64 pt) snap to Quarters.
    /// - Top edge (`edgeThreshold` = 18 pt) snaps to Maximize.
    /// - Left / Right edges snap to Left / Right Half.
    /// - Bottom edge snaps to Left / Center / Right Third.
    public static func dragSnapZone(
        at point: CGPoint,
        in screenFrame: CGRect,
        edgeThreshold: CGFloat = 18,
        cornerSize: CGFloat = 64
    ) -> WindowTileLayout? {
        let distLeft = point.x - screenFrame.minX
        let distRight = screenFrame.maxX - point.x
        let distBottom = point.y - screenFrame.minY
        let distTop = screenFrame.maxY - point.y
        guard min(distLeft, distRight, distBottom, distTop) >= 0 else { return nil }

        let nearLeft = distLeft <= edgeThreshold
        let nearRight = distRight <= edgeThreshold
        let nearTop = distTop <= edgeThreshold
        let nearBottom = distBottom <= edgeThreshold

        let inLeftCornerBand = distLeft <= cornerSize
        let inRightCornerBand = distRight <= cornerSize
        let inTopCornerBand = distTop <= cornerSize
        let inBottomCornerBand = distBottom <= cornerSize

        // 1. Corners -> Quarters
        if (nearLeft && inTopCornerBand) || (nearTop && inLeftCornerBand) {
            return .topLeft
        }
        if (nearRight && inTopCornerBand) || (nearTop && inRightCornerBand) {
            return .topRight
        }
        if (nearLeft && inBottomCornerBand) || (nearBottom && inLeftCornerBand) {
            return .bottomLeft
        }
        if (nearRight && inBottomCornerBand) || (nearBottom && inRightCornerBand) {
            return .bottomRight
        }

        // 2. Top edge -> Maximize
        if nearTop {
            return .maximize
        }

        // 3. Left / Right edges -> Halves
        if nearLeft {
            return .leftHalf
        }
        if nearRight {
            return .rightHalf
        }

        // 4. Bottom edge -> Thirds
        if nearBottom {
            let relativeX = (point.x - screenFrame.minX) / max(1, screenFrame.width)
            if relativeX < (1.0 / 3.0) {
                return .firstThird
            } else if relativeX < (2.0 / 3.0) {
                return .centerThird
            } else {
                return .lastThird
            }
        }

        return nil
    }
}
