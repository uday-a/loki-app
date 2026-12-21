import AppKit
import SwiftUI

/// App-wide appearance mode (Dark, Light, or System).
public enum AppAppearance: String, CaseIterable, Identifiable, Sendable {
    case dark = "dark"
    case light = "light"
    case system = "system"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .dark: return "Dark"
        case .light: return "Light"
        case .system: return "System"
        }
    }

    public var icon: String {
        switch self {
        case .dark: return "moon.fill"
        case .light: return "sun.max.fill"
        case .system: return "circle.lefthalf.filled"
        }
    }

    public var colorScheme: ColorScheme? {
        switch self {
        case .dark: return .dark
        case .light: return .light
        case .system: return nil
        }
    }

    public var nsAppearance: NSAppearance? {
        switch self {
        case .dark: return NSAppearance(named: .darkAqua)
        case .light: return NSAppearance(named: .aqua)
        case .system: return nil
        }
    }
}

/// Loki Design System v1 (ai_docs/design-system.md) — one recipe for every
/// surface: sidebar, main content, menu bar popover, overlays.
///
/// Point of view: Loki's surfaces are objects, and an object's form is
/// its state — a key that sits up while its gesture is live, a cup that
/// drains with the countdown. Settings stay a quiet grey panel. Each colour
/// has one job:
/// `lokiGreen` = on (switches, live dot), `stateError` = error,
/// `selectedFill` = the chosen option / one primary action,
/// `surfaceRaised` = hover / current nav item, module tints = which module
/// (on its glyph, only while on). No row fills for "enabled", no chips.
public enum UI {
    private static func dynamic(
        dark: (CGFloat, CGFloat, CGFloat, CGFloat),
        light: (CGFloat, CGFloat, CGFloat, CGFloat)
    ) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let c = isDark ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: c.3)
        })
    }

    static func adaptiveColor(_ dark: UInt32, _ light: UInt32) -> Color {
        func components(_ rgb: UInt32) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
            (CGFloat((rgb >> 16) & 0xff) / 255, CGFloat((rgb >> 8) & 0xff) / 255, CGFloat(rgb & 0xff) / 255, 1)
        }
        return dynamic(dark: components(dark), light: components(light))
    }

    // MARK: - Spacing (4 pt grid: 4 · 8 · 12 · 16 · 20 · 24 · 32)
    public static let spaceXS: CGFloat = 4
    public static let spaceSM: CGFloat = 8
    public static let spaceMD: CGFloat = 12
    public static let spaceLG: CGFloat = 16
    public static let spaceXL: CGFloat = 24

    public static let pagePadding: CGFloat = 32
    public static let sectionSpacing: CGFloat = 24
    public static let cardPadding: CGFloat = 16
    public static let compactCardHorizontalInset: CGFloat = 14
    public static let rowSpacing: CGFloat = 12
    /// Where an IconRow's text starts (20 pt icon + rowSpacing): dividers under rows start here.
    public static let rowLabelInset: CGFloat = 32
    public static let contentMaxWidth: CGFloat = 840

    // MARK: - Radii (6 · 8 · 12 · 16; nested = outer − padding)
    public static let popupRadius: CGFloat = 16      // popover, overlay, rephrase card
    public static let cardRadius: CGFloat = 12       // card, row group
    public static let controlRadius: CGFloat = 8     // control, nav item, well, 28 pt tile
    public static let keycapRadius: CGFloat = 6      // keycap, small pill
    /// Floating panels holding objects (popover, rephrase card): 12 pt
    /// tiles + 8 pt inset, or 8 pt wells + 12 pt padding.
    public static let objectPanelRadius: CGFloat = 20

    // MARK: - Surfaces & Borders
    public static let sidebarBackground = adaptiveColor(0x181D2A, 0xF9F9F9)
    public static let detailBackground = adaptiveColor(0x121826, 0xFFFFFF)
    public static let panelFill = detailBackground
    public static let tileFill = adaptiveColor(0x1B2130, 0xFCFCFC)
    public static let surfaceRaised = adaptiveColor(0x242936, 0xF3F3F3)
    /// A raised popup slip (the chosen row): lighter than `surfaceInset` in both modes.
    public static let slipRaised = adaptiveColor(0x242936, 0xFFFFFF)
    public static let navSelectedFill = adaptiveColor(0x282C39, 0xE8E8E8)
    public static let navHoverFill = dynamic(dark: (1, 1, 1, 0.045), light: (0, 0, 0, 0.035))
    public static let surfaceInset = adaptiveColor(0x111723, 0xF3F3F3)
    /// Subtle inset wash inside a card (badges, hover pills, cup interior).
    public static let insetFill = dynamic(dark: (1.0, 1.0, 1.0, 0.055), light: (0.0, 0.0, 0.0, 0.045))
    /// Row and control hover wash inside a card.
    public static let hoverFill = insetFill
    /// Card and control borders (whisper-quiet structure).
    public static let cardBorder = dynamic(dark: (1.0, 1.0, 1.0, 0.07), light: (0.0, 0.0, 0.0, 0.075))
    public static let controlBorder = dynamic(dark: (1.0, 1.0, 1.0, 0.085), light: (0.0, 0.0, 0.0, 0.085))
    /// Hairline dividers between rows inside a card.
    public static let hairline = dynamic(dark: (1.0, 1.0, 1.0, 0.055), light: (0.0, 0.0, 0.0, 0.06))
    /// Popover, overlay, rephrase card outer ring.
    public static let overlayBorder = dynamic(dark: (1.0, 1.0, 1.0, 0.11), light: (0.0, 0.0, 0.0, 0.11))
    /// Top-lit rim and bottom rim on tiles/cards.
    public static let rimTop = dynamic(dark: (1.0, 1.0, 1.0, 0.095), light: (0.0, 0.0, 0.0, 0.065))
    public static let rimBottom = dynamic(dark: (1.0, 1.0, 1.0, 0.045), light: (0.0, 0.0, 0.0, 0.095))
    /// Physical 2.5pt ledge under raised keys and cards.
    public static let keyLedge = dynamic(dark: (0.0, 0.0, 0.0, 0.55), light: (0.0, 0.0, 0.0, 0.11))
    /// Off-state switch track.
    public static let switchOffTrack = dynamic(dark: (1.0, 1.0, 1.0, 0.30), light: (0.0, 0.0, 0.0, 0.18))

    // MARK: - Text (contrast on detailBackground & surfaceInset, ≥ 4.5:1 in both modes)
    public static let textPrimary = adaptiveColor(0xE4E4E7, 0x1A1C1F)
    public static let textSecondary = adaptiveColor(0xBBBCC2, 0x5D5D5D)
    public static let textMuted = adaptiveColor(0x999DA8, 0x656565)
    public static let textTertiary = textMuted
    public static let iconGray = adaptiveColor(0x858995, 0x656565)
    /// Adaptive diff colors (≥ 4.5:1 in both Dark and Light modes).
    public static let diffRemoved = dynamic(dark: (1.0, 0.46, 0.46, 1.0), light: (0.78, 0.16, 0.16, 1.0))
    public static let diffAdded = dynamic(dark: (0.36, 0.78, 1.0, 1.0), light: (0.04, 0.40, 0.76, 1.0))

    // MARK: - State (one job each)
    /// On: switches and the engine / live dot only (#30C67C dark · #1FA862 light).
    public static let lokiGreen = dynamic(dark: (0.188, 0.776, 0.486, 1.0), light: (0.122, 0.659, 0.384, 1.0))
    public static let accent = lokiGreen
    /// Error dot / text (#FF5F57 dark · #D93830 light).
    public static let stateError = dynamic(dark: (1.0, 0.373, 0.341, 1.0), light: (0.851, 0.220, 0.188, 1.0))
    /// The chosen option and the one primary action.
    public static let selectedFill = dynamic(dark: (0.949, 0.949, 0.961, 1.0), light: (0.094, 0.102, 0.125, 1.0))
    public static let selectedText = dynamic(dark: (0.067, 0.071, 0.082, 1.0), light: (1.0, 1.0, 1.0, 1.0))
    public static let selectedSegmentFill = navSelectedFill
    public static let selectedSegmentText = textPrimary
    static let nativeSegmentTint = adaptiveColor(0x414959, 0x515767)

    // MARK: - Module identity (glyph colour, always shown; never means on/off)
    public static let writingAccent = Color(red: 0.310, green: 0.557, blue: 0.969)    // #4F8EF7
    public static let voiceAccent = Color(red: 0.949, green: 0.443, blue: 0.353)      // #F2715A
    public static let caffeinateAccent = Color(red: 0.941, green: 0.663, blue: 0.231) // #F0A93B
    public static let clipboardAccent = Color(red: 0.247, green: 0.773, blue: 0.604)  // #3FC59A
    public static let windowsAccent = Color(red: 0.659, green: 0.522, blue: 0.969)    // #A885F7
    public static let promptsAccent = Color(red: 0.925, green: 0.396, blue: 0.659)    // #EC65A8 rose
    public static let redactAccent = Color(red: 0.851, green: 0.467, blue: 0.341)     // #D97757 clay
    public static let cleanerAccent = Color(red: 0.950, green: 0.550, blue: 0.250)    // #F28C40 amber
    public static let diskAccent = Color(red: 0.850, green: 0.350, blue: 0.750)       // #D959BF magenta
    public static let statsAccent = Color(red: 0.200, green: 0.650, blue: 0.900)      // #33A6E6 electric blue
    public static let devMonitorAccent = Color(red: 0.176, green: 0.800, blue: 0.690) // #2DCCB0 mint cyan
    // Page colour for system pages (Dashboard is white, Settings stays grey).
    public static let modelsAccent = Color(red: 0.231, green: 0.714, blue: 0.788)     // #3BB6C9 teal

    // MARK: - Type (7 steps; semibold is the heaviest weight)
    public static let pageTitleFont = Font.system(size: 25, weight: .semibold)        // page header title (PageHeader)
    public static let titleFont = Font.system(size: 15, weight: .semibold)            // app name, card heading
    public static let cardTitleFont = Font.system(size: 13, weight: .semibold)        // headline: row title
    public static let bodyFont = Font.system(size: 13, weight: .regular)
    public static let bodyMediumFont = Font.system(size: 13, weight: .medium)
    public static let secondaryFont = Font.system(size: 12, weight: .regular)         // subhead
    public static let captionFont = Font.system(size: 11, weight: .medium)
    /// Every section label, sidebar and content: 10 semibold, tracked, UPPERCASE, tertiary.
    public static let overlineFont = Font.system(size: 10, weight: .semibold)
    public static let overlineTracking: CGFloat = 0.6
    public static let statFont = Font.system(size: 28, weight: .semibold)   // same face as every other figure
    public static let leadFont = Font.system(size: 32, weight: .semibold)
    public static let monoFont = Font.system(size: 11, weight: .regular, design: .monospaced)
    /// Figures on objects (today's count, countdowns): mono so digits don't jump.
    public static let figureFont = Font.system(size: 24, weight: .medium, design: .monospaced)
    /// A word in a figure's slot ("Unplugged" beside "9.9 W"): same size, proportional.
    public static let figureWordFont = Font.system(size: 24, weight: .medium)
    /// Deprecated alias: section titles now use the overline style.
    public static let sectionTitleFont = overlineFont

    // MARK: - Motion (nothing over 250 ms except ambient; no spring overshoot)
    public enum Motion {
        public static let instant = Animation.easeOut(duration: 0.10)    // press, hover in
        public static let quick = Animation.easeOut(duration: 0.15)      // hover out, switch, pill, text swap
        public static let standard = Animation.smooth(duration: 0.20)    // state change
        public static let enter: TimeInterval = 0.22                     // panels appear (easeOut, rise 4 pt)
        /// ⌥V, ⌥P, ⌥W: opened many times a day from the keyboard, so they arrive almost at once.
        public static let keyboardEnter: TimeInterval = 0.12
        public static let exit: TimeInterval = 0.16                      // panels leave (easeIn, drop 4 pt)
        /// Object levels (a cup draining): eases like liquid, never snaps.
        public static let pour = Animation.smooth(duration: 0.6)
        /// A value, bar or section moving to a new place: critically damped, no
        /// overshoot (Apple's repositioning spring). Charts, expand/collapse.
        public static let settle = Animation.spring(response: 0.4, dampingFraction: 1)
        /// Only after a click or drag lets go (treemap zoom, a toggle thumb): a little bounce.
        public static let release = Animation.spring(response: 0.3, dampingFraction: 0.8)
    }
}

public extension View {
    /// The first reading or action on a module page, using the page's existing tint.
    func moduleLead() -> some View {
        modifier(ModuleLeadSurface())
    }

    /// The same flat, neutral tile used behind readings in the menu bar.
    func cardSurface(isSelected: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous)
        return background(shape.fill(isSelected ? UI.navSelectedFill : UI.tileFill))
            .overlay { if !isSelected { shape.strokeBorder(UI.hairline) } }
    }

    func pageBackground() -> some View {
        background(UI.panelFill)
    }

    func tileSurface(cornerRadius: CGFloat = UI.cardRadius) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return background(shape.fill(UI.tileFill))
            .overlay(shape.strokeBorder(UI.hairline))
    }

    /// Floating panel (popover, rephrase card): dark glass under the card
    /// surface at 72%, so the glass reads behind its objects.
    func objectPanelSurface() -> some View {
        modifier(ObjectPanelSurface()).focusEffectDisabled()
    }

    /// Double-Well recessed inner surface inside a card.
    func insetWell(cornerRadius: CGFloat = UI.controlRadius) -> some View {
        self
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(UI.surfaceInset)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(UI.controlBorder, lineWidth: 1)
            )
    }

    /// Standard macOS HIG: desktop buttons, switches, menus, and sidebar rows
    /// keep the native arrow cursor (`NSCursor.arrow`) rather than a web-style
    /// pointing hand. Retained as a no-op modifier for call-site compatibility.
    func pointerCursor(_ enabled: Bool = true) -> some View {
        self
    }

    /// Native macOS `.sidebar` behind-window vibrancy blended with `UI.sidebarBackground`
    /// (falling back to solid `UI.sidebarBackground` when Reduce Transparency is on).
    func sidebarVibrancyBackground() -> some View {
        modifier(SidebarVibrancyModifier())
    }

    /// Marks a search `TextField` container so pressing `⌘F` (`Edit › Find…`)
    /// focuses its underlying `NSTextField` automatically.
    func searchableFieldAnchor() -> some View {
        background(SearchFieldFocusAnchor().frame(width: 0, height: 0))
    }
}

public extension Notification.Name {
    static let lokiFocusSearchField = Notification.Name("com.uday.loki.focusSearchField")
}

private struct SidebarVibrancyModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        content.background(
            ZStack {
                if !reduceTransparency {
                    SidebarVisualEffectView()
                }
                UI.sidebarBackground.opacity(reduceTransparency ? 1.0 : 0.94)
            }
            .ignoresSafeArea()
        )
    }
}

private struct SidebarVisualEffectView: NSViewRepresentable {
    @Environment(\.colorScheme) private var colorScheme

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        view.appearance = NSAppearance(named: colorScheme == .light ? .aqua : .darkAqua)
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.appearance = NSAppearance(named: colorScheme == .light ? .aqua : .darkAqua)
    }
}

private struct SearchFieldFocusAnchor: NSViewRepresentable {
    func makeNSView(context: Context) -> SearchFieldFocusNSView {
        SearchFieldFocusNSView()
    }

    func updateNSView(_ nsView: SearchFieldFocusNSView, context: Context) {}
}

private final class SearchFieldFocusNSView: NSView {
    private var observer: NSObjectProtocol?

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil, let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
        guard window != nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: .lokiFocusSearchField,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.focusNearestTextField()
            }
        }
    }

    private func focusNearestTextField() {
        guard let window, window.isVisible else { return }
        var container: NSView? = superview
        while let current = container {
            if let field = Self.findEditableTextField(in: current) {
                window.makeFirstResponder(field)
                field.selectText(nil)
                return
            }
            container = current.superview
        }
    }

    private static func findEditableTextField(in root: NSView) -> NSTextField? {
        if let tf = root as? NSTextField, tf.isEditable, !tf.isHiddenOrHasHiddenAncestor {
            return tf
        }
        for sub in root.subviews {
            if let found = findEditableTextField(in: sub) {
                return found
            }
        }
        return nil
    }
}

/// A slip (a suggestion as an object): sunk while it isn't ready, raised
/// on a ledge once it can be applied. Rephrase card, hover list.
struct ObjectSlip: ViewModifier {
    let isUp: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous)
        content
            .background(shape.fill(isUp ? UI.slipRaised : UI.surfaceInset))
            .overlay {
                if !isUp { shape.strokeBorder(UI.controlBorder, lineWidth: 1) }
            }
            .background(shape.fill(UI.keyLedge).offset(y: isUp ? 2.5 : 0))   // the slip's side
            .offset(y: isUp ? 0 : 1.5)
            .animation(reduceMotion ? nil : UI.Motion.standard, value: isUp)
    }
}

public extension View {
    func objectSlip(isUp: Bool) -> some View { modifier(ObjectSlip(isUp: isUp)) }
}

private struct ObjectPanelSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: UI.objectPanelRadius, style: .continuous)
        content
            .background(
                ZStack {
                    FrostedGlass(cornerRadius: UI.objectPanelRadius)
                    shape.fill(UI.panelFill.opacity(reduceTransparency ? 1 : 0.78))
                }
            )
            .overlay(shape.stroke(UI.overlayBorder, lineWidth: 1))
    }
}

/// Native macOS popover glass (blurs what's behind the panel), rounded and
/// adaptive to the active Light / Dark appearance.
struct FrostedGlass: NSViewRepresentable {
    var cornerRadius: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.appearance = NSAppearance(named: colorScheme == .light ? .aqua : .darkAqua)
        view.blendingMode = .behindWindow
        view.state = .active
        view.wantsLayer = true
        view.layer?.cornerRadius = cornerRadius
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.appearance = NSAppearance(named: colorScheme == .light ? .aqua : .darkAqua)
    }
}
