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
/// Point of view (v2): Loki's surfaces are objects, and an object's form is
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
    /// v2 floating panels holding objects (popover, rephrase card): 12 pt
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

    /// v2 floating panel (popover, rephrase card): dark glass under the card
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

/// A v2 slip (a suggestion as an object): sunk while it isn't ready, raised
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

/// Calibrated tick-ruler scale bar.
public struct TickRulerBar: View {
    let progress: Double // 0.0 ... 1.0
    let leftLabel: String
    let midLabel: String
    let rightLabel: String
    var ticks: Int = 29

    public init(
        progress: Double,
        leftLabel: String,
        midLabel: String,
        rightLabel: String,
        ticks: Int = 29
    ) {
        self.progress = min(1.0, max(0.0, progress))
        self.leftLabel = leftLabel
        self.midLabel = midLabel
        self.rightLabel = rightLabel
        self.ticks = max(9, ticks)
    }

    public var body: some View {
        let litTicks = Int((progress * Double(ticks)).rounded())
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(0..<ticks, id: \.self) { idx in
                    let isMajor = idx == 0 || idx == ticks / 2 || idx == ticks - 1 || idx % 7 == 0
                    let isLit = idx < litTicks
                    let isMarker = idx == max(0, litTicks - 1) && progress > 0.05
                    Rectangle()
                        .fill(
                            isMarker
                                ? UI.lokiGreen
                                : (isLit ? UI.textPrimary.opacity(isMajor ? 0.78 : 0.45) : UI.textPrimary.opacity(isMajor ? 0.22 : 0.10))
                        )
                        .frame(width: isMarker ? 2 : 1, height: isMajor ? 11 : 7)
                    if idx < ticks - 1 {
                        Spacer(minLength: 1)
                    }
                }
            }
            .frame(height: 12)

            HStack {
                Text(leftLabel)
                Spacer()
                Text(midLabel)
                Spacer()
                Text(rightLabel)
            }
            .font(UI.captionFont.monospacedDigit())
            .foregroundStyle(UI.textMuted)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Remaining time scale, \(leftLabel) to \(rightLabel), \(Int((progress * 100).rounded())) percent")
    }
}

/// Custom monochrome/emerald capsule toggle style that replaces macOS's
/// default bright system-blue switches across all cards.
public struct LokiSwitchToggleStyle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The on-track colour (default green). Drawn by Loki, so it keeps its colour
    /// when the window isn't key, unlike the system switch, which turns grey.
    let tint: Color
    public init(tint: Color = UI.lokiGreen) { self.tint = tint }

    public func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            SwitchTrackLabel(isOn: configuration.isOn, reduceMotion: reduceMotion, tint: tint)
        }
        .buttonStyle(SwitchPressButtonStyle(isOn: configuration.isOn, reduceMotion: reduceMotion, tint: tint))
        // VoiceOver sees a native switch named by the Toggle's own label
        // (the custom Button alone read as "button, Off" with no name).
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}

/// The hand cursor only where a click will do something.
private struct EnabledPointerCursor: ViewModifier {
    let isEnabled: Bool
    func body(content: Content) -> some View {
        if isEnabled { content.pointerCursor() } else { content }
    }
}

private struct SwitchTrackLabel: View {
    let isOn: Bool
    let reduceMotion: Bool
    var isPressed: Bool = false
    var tint: Color = UI.lokiGreen
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule(style: .continuous)
                // Off track visible on both dark and light cards (≥ 3:1 non-text).
                .fill(isOn ? tint : UI.switchOffTrack)
                .frame(width: 32, height: 18)
            Capsule(style: .continuous)
                .fill(Color.white)
                .frame(width: isPressed ? 17 : 14, height: 14)
                .padding(.horizontal, 2)
                .shadow(color: .black.opacity(0.25), radius: 1, x: 0, y: 1)
        }
        .frame(minWidth: 32, minHeight: 24)                     // ≥ 24 pt hit target
        .opacity(isEnabled ? 1 : 0.4)                           // a disabled switch must look disabled (same dim as PanelButtonStyle)
        .contentShape(Rectangle())
        .modifier(EnabledPointerCursor(isEnabled: isEnabled))
        .animation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.14), value: isOn)
        .animation(reduceMotion ? nil : UI.Motion.instant, value: isPressed)
    }
}

private struct SwitchPressButtonStyle: ButtonStyle {
    let isOn: Bool
    let reduceMotion: Bool
    var tint: Color = UI.lokiGreen

    func makeBody(configuration: Configuration) -> some View {
        SwitchTrackLabel(isOn: isOn, reduceMotion: reduceMotion, isPressed: configuration.isPressed, tint: tint)
            .overlay(alignment: .bottom) { ButtonFocusCue() }
    }
}

/// 34x34 squircle module badge: crisp monochrome with a
/// subtle active rim and emerald/white glyph.
public struct ModuleSquircleBadge: View {
    let symbol: String
    /// Module colour: fills the tile while active. nil = neutral tile.
    let color: Color?
    var isActive: Bool = true
    var size: CGFloat = 34

    public init(symbol: String, color: Color? = nil, isActive: Bool = true, size: CGFloat = 34) {
        self.symbol = symbol
        self.color = color
        self.isActive = isActive
        self.size = size
    }

    public var body: some View {
        // ModuleTile (design system §2): one neutral raised squircle with the
        // glyph in the module's colour, on or off — colour is identity, never
        // state (state is the switch and its text). No gradients, no rings.
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(UI.surfaceRaised)
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                        .stroke(UI.overlayBorder, lineWidth: 1)
                )
            Image(systemName: symbol)
                .font(.system(size: size * 0.46, weight: .medium))
                .foregroundStyle(color ?? (isActive ? UI.textPrimary : UI.textTertiary))
        }
        .frame(width: size, height: size)
        .animation(UI.Motion.quick, value: isActive)
    }
}

/// Vector-drawn Google "G" mark (Blue, Red, Yellow, Green) for Gemma models.
public struct GoogleGMark: View {
    var size: CGFloat = 15

    public init(size: CGFloat = 15) {
        self.size = size
    }

    public var body: some View {
        Canvas { context, canvasSize in
            let w = min(canvasSize.width, canvasSize.height)
            let center = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
            let stroke = w * 0.21
            let radius = (w - stroke) / 2
            let style = StrokeStyle(lineWidth: stroke, lineCap: .butt)

            let blue = Color(red: 0.259, green: 0.522, blue: 0.957)   // #4285F4
            let red = Color(red: 0.918, green: 0.263, blue: 0.208)    // #EA4335
            let yellow = Color(red: 0.984, green: 0.737, blue: 0.020) // #FBBC05
            let green = Color(red: 0.204, green: 0.659, blue: 0.325)  // #34A853

            func arc(from startDeg: Double, to endDeg: Double) -> Path {
                var p = Path()
                p.addArc(center: center, radius: radius,
                         startAngle: .degrees(startDeg), endAngle: .degrees(endDeg), clockwise: false)
                return p
            }

            // In Canvas (y-down): 0° is 3 o'clock, 90° is 6 o'clock, 180° is 9 o'clock, 270° (-90°) is 12 o'clock.
            // Red top-left/top arc: 215° -> 318°
            context.stroke(arc(from: 215, to: 318), with: .color(red), style: style)
            // Yellow left arc: 145° -> 215°
            context.stroke(arc(from: 145, to: 215), with: .color(yellow), style: style)
            // Green bottom arc: 48° -> 145°
            context.stroke(arc(from: 48, to: 145), with: .color(green), style: style)
            // Blue bottom-right arc: -12° -> 48°
            context.stroke(arc(from: -12, to: 48), with: .color(blue), style: style)

            // Blue horizontal crossbar
            let barHeight = stroke * 0.92
            let barRect = CGRect(
                x: center.x - stroke * 0.10,
                y: center.y - barHeight / 2,
                width: radius + stroke * 0.52,
                height: barHeight
            )
            context.fill(Path(barRect), with: .color(blue))
        }
        .frame(width: size, height: size)
    }
}

/// Squircle badge for a model row: Apple logo for Apple Intelligence, Google "G"
/// mark for Google Gemma models, or CPU icon for other models.
public struct ModelProviderBadge: View {
    let model: ModelInfo
    var isActive: Bool = true
    var size: CGFloat = 32

    public init(model: ModelInfo, isActive: Bool = true, size: CGFloat = 32) {
        self.model = model
        self.isActive = isActive
        self.size = size
    }

    private var isGoogleGemma: Bool {
        model.id.lowercased().contains("gemma") || model.name.lowercased().contains("gemma")
    }

    public var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(UI.surfaceRaised)
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                        .stroke(UI.overlayBorder, lineWidth: 1)
                )
            if model.isBuiltInAppleModel {
                Image(systemName: "apple.logo")
                    .font(.system(size: size * 0.46, weight: .medium))
                    .foregroundStyle(UI.textPrimary)
            } else if isGoogleGemma {
                GoogleGMark(size: size * 0.48)
            } else {
                Image(systemName: "cpu")
                    .font(.system(size: size * 0.46, weight: .medium))
                    .foregroundStyle(UI.modelsAccent)
            }
        }
        .frame(width: size, height: size)
        .animation(UI.Motion.quick, value: isActive)
    }
}

/// 28-tick vertical micro-equalizer chart.
public struct SegmentedMeterBar: View {
    let progress: Double // 0.0 ... 1.0
    var segments: Int = 28
    var activeColor: Color = Color.white.opacity(0.82)

    private static let heights: [CGFloat] = [
        0.32, 0.42, 0.54, 0.46, 0.64, 0.78, 0.68, 0.52,
        0.74, 0.90, 0.80, 0.62, 0.86, 1.00, 0.84, 0.66,
        0.54, 0.76, 0.92, 0.74, 0.58, 0.48, 0.68, 0.82,
        0.64, 0.50, 0.60, 0.44
    ]

    public init(progress: Double, segments: Int = 28, activeColor: Color = Color.white.opacity(0.82)) {
        self.progress = min(1.0, max(0.0, progress))
        self.segments = max(8, segments)
        self.activeColor = activeColor
    }

    public var body: some View {
        let filledCount = Int((progress * Double(segments)).rounded())
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<segments, id: \.self) { idx in
                let isActive = idx < filledCount
                let isLeadingEdge = isActive && idx == filledCount - 1
                let hScale = Self.heights[idx % Self.heights.count]
                let barHeight = max(4, 18 * hScale)
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(
                        isActive
                            ? AnyShapeStyle(
                                LinearGradient(
                                    colors: [
                                        isLeadingEdge ? UI.lokiGreen : activeColor.opacity(0.92),
                                        isLeadingEdge ? UI.lokiGreen.opacity(0.68) : activeColor.opacity(0.52)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            : AnyShapeStyle(Color.white.opacity(0.08))
                    )
                    .overlay(alignment: .top) {
                        RoundedRectangle(cornerRadius: 1, style: .continuous)
                            .fill(
                                isActive
                                    ? (isLeadingEdge ? UI.lokiGreen : Color.white.opacity(0.96))
                                    : Color.white.opacity(0.14)
                            )
                            .frame(height: isActive ? 2 : 1.5)
                    }
                    .frame(width: 2, height: barHeight)
                    .frame(maxWidth: .infinity, alignment: .bottom)
            }
        }
        .frame(height: 18, alignment: .bottom)
    }
}

struct ButtonFocusCue: View {
    var color: Color = UI.textPrimary
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        if isFocused {
            Capsule()
                .fill(color)
                .frame(width: 10, height: 2)
                .padding(.bottom, 2)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// Capsule/pill button with optional leading status dot (`• Action`)
/// or high-contrast white primary style (`isPrimary`).
public struct PanelButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var isDestructive = false
    var isPrimary = false
    var dotColor: Color? = nil

    public init(isDestructive: Bool = false, isPrimary: Bool = false, dotColor: Color? = nil) {
        self.isDestructive = isDestructive
        self.isPrimary = isPrimary
        self.dotColor = dotColor
    }

    public func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && isEnabled
        HStack(spacing: 6) {
            if let dotColor {
                Circle()
                    .fill(dotColor)
                    .frame(width: 5.5, height: 5.5)
            }
            configuration.label
        }
        // A button label never wraps or squeezes letter by letter ("Sto / p");
        // the layout around it adapts instead (ViewThatFits, icon-only rows).
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .font(.system(size: 12, weight: isPrimary ? .semibold : .medium))
        .foregroundStyle(
            isPrimary
                ? UI.selectedText
                : (isDestructive ? UI.stateError : UI.textPrimary)
        )
        .padding(.horizontal, 12)
        .padding(.vertical, 5.5)
        // v2: a key. Opaque so its ledge doesn't show through; pressing sets
        // it down onto the ledge instead of shrinking it.
        .background(
            Capsule(style: .continuous)
                .fill(isPrimary ? UI.selectedFill : UI.surfaceRaised)
                .overlay(Capsule(style: .continuous).fill(UI.insetFill.opacity(pressed ? 1.5 : 0)))
        )
        .overlay(
            Capsule(style: .continuous)
                .stroke(isPrimary ? Color.clear : UI.controlBorder, lineWidth: 1)
        )
        .offset(y: pressed && !reduceMotion ? 1.5 : 0)
        .background(Capsule(style: .continuous).fill(UI.keyLedge).offset(y: 1.5))   // the key's side
        .opacity(isEnabled ? 1.0 : 0.40)
        .pointerCursor(isEnabled)
        .overlay(alignment: .bottom) { ButtonFocusCue(color: isPrimary ? UI.selectedText : UI.textPrimary) }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: pressed)
    }
}

/// Tactile press button style for cards, pills, and icon actions (`scale(0.93)` over 120ms easeOut).
public struct ScalePressButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && isEnabled
        configuration.label
            .scaleEffect(pressed && !reduceMotion ? 0.93 : 1.0)
            .opacity(pressed ? 0.88 : (isEnabled ? 1.0 : 0.45))
            .pointerCursor(isEnabled)
            .overlay(alignment: .bottom) { ButtonFocusCue() }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: pressed)
    }
}

/// Physical tile button style for object tiles (`DockTile`, `OnDeviceTile`,
/// `sidebarEngineCard`): depresses 1.5pt onto its ledge with a subtle surface
/// brighten on press, respecting Reduce Motion.
public struct InteractiveTileButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && isEnabled
        configuration.label
            .overlay(
                RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous)
                    .fill(UI.insetFill.opacity(pressed ? 1.0 : 0))
                    .allowsHitTesting(false)
            )
            .scaleEffect(pressed && !reduceMotion ? 0.988 : 1.0)
            .offset(y: pressed && !reduceMotion ? 1.2 : 0)
            .pointerCursor(isEnabled)
            .overlay(alignment: .bottom) { ButtonFocusCue() }
            .animation(reduceMotion ? nil : UI.Motion.instant, value: pressed)
    }
}

/// Crisp keyboard keycap badge (`⌘`, `⌥`, `Space`, `Esc`).
public struct Keycap: View {
    let text: String

    public init(_ text: String) {
        self.text = text
    }

    public var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundStyle(UI.textSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .frame(minWidth: 22)
            .background(
                RoundedRectangle(cornerRadius: UI.keycapRadius, style: .continuous)
                    .fill(UI.surfaceInset)
                    .shadow(color: UI.keyLedge, radius: 0, x: 0, y: 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: UI.keycapRadius, style: .continuous)
                    .stroke(UI.controlBorder, lineWidth: 1)
            )
    }
}

/// Subtle pill tag used for model badges and history metadata.
public struct BadgePill: View {
    let text: String
    var isAccent: Bool = false

    public init(_ text: String, isAccent: Bool = false) {
        self.text = text
        self.isAccent = isAccent
    }

    public var body: some View {
        Text(text)
            .font(UI.captionFont)
            .tracking(0.2)
            .foregroundStyle(isAccent ? UI.textPrimary : UI.textSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .background(
                Capsule(style: .continuous)
                    .fill(UI.surfaceInset)
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(UI.controlBorder, lineWidth: 1)
            )
    }
}

/// Header block used at the top of every page: large title, one-line
/// gray subtitle, optional trailing action.
public struct PageHeader<Trailing: View>: View {
    let title: String
    let subtitle: String
    var symbol: String? = nil
    var tint: Color? = nil
    @ViewBuilder var trailing: Trailing

    public init(
        title: String,
        subtitle: String,
        symbol: String? = nil,
        tint: Color? = nil,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) {
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.tint = tint
        self.trailing = trailing()
    }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) {
                heading.frame(minWidth: 240, idealWidth: 360, maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 12)
                trailing.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 14) {
                heading
                trailing
            }
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 8) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(tint ?? UI.iconGray)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(UI.pageTitleFont)
                    .foregroundStyle(UI.textPrimary)
                    .accessibilityAddTraits(.isHeader)
            }
            Text(subtitle)
                .font(UI.secondaryFont)
                .foregroundStyle(UI.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Two related groups share the taller intrinsic height in columns and remain
/// in reading order with natural heights when the detail pane narrows.
struct OverviewColumns<Primary: View, Secondary: View>: View {
    var primaryFraction: CGFloat = 0.58
    @ViewBuilder var primary: Primary
    @ViewBuilder var secondary: Secondary

    var body: some View {
        OverviewColumnLayout(primaryFraction: primaryFraction) {
            VStack(alignment: .leading, spacing: UI.spaceLG) { primary }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            VStack(alignment: .leading, spacing: UI.spaceLG) { secondary }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

private struct OverviewColumnLayout: Layout {
    let primaryFraction: CGFloat
    private let gap = UI.spaceLG

    private func columnWidths(in width: CGFloat) -> (primary: CGFloat, secondary: CGFloat)? {
        let first = ((width - gap) * primaryFraction).rounded(.down)
        let second = width - first - gap
        guard min(first, second) >= 270 else { return nil }
        return (first, second)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? UI.contentMaxWidth
        let columns = columnWidths(in: width)
        let first = subviews[0].sizeThatFits(.init(width: columns?.primary ?? width, height: nil))
        let second = subviews[1].sizeThatFits(.init(width: columns?.secondary ?? width, height: nil))
        let height = columns == nil ? first.height + gap + second.height : max(first.height, second.height)
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let columns = columnWidths(in: bounds.width)
        let firstWidth = columns?.primary ?? bounds.width
        let secondWidth = columns?.secondary ?? bounds.width
        let firstNatural = subviews[0].sizeThatFits(.init(width: firstWidth, height: nil))
        let secondNatural = subviews[1].sizeThatFits(.init(width: secondWidth, height: nil))
        let sharedHeight = columns.map { _ in max(firstNatural.height, secondNatural.height) }
        let first = ProposedViewSize(width: firstWidth, height: sharedHeight)
        subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: first)
        var next = bounds.origin
        if let columns {
            next.x += columns.primary + gap
        } else {
            next.y += firstNatural.height + gap
        }
        subviews[1].place(at: next, anchor: .topLeading,
                          proposal: .init(width: secondWidth, height: sharedHeight))
    }
}

/// Keeps cards readable as the detail pane narrows, using fewer columns when needed.
struct AdaptiveCardGrid<Content: View>: View {
    var minimumColumnWidth: CGFloat = 420
    var maximumColumns: Int = 2
    var spacing: CGFloat = UI.sectionSpacing
    @ViewBuilder var content: Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach((1...maximumColumns).reversed(), id: \.self) { count in
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: spacing, alignment: .topLeading), count: count),
                    alignment: .leading,
                    spacing: spacing
                ) {
                    content
                }
                .frame(minWidth: count == 1 ? 0 : minimumColumnWidth * CGFloat(count) + spacing * CGFloat(count - 1))
            }
        }
    }
}

/// Shared page scaffold with a sticky top header (title + subtitle + optional
/// trailing action) and a vertically scrolling, horizontally centered content column.
public struct DetailPageScaffold<Trailing: View, Content: View>: View {
    let title: String
    let subtitle: String
    var symbol: String? = nil
    /// Page colour: row icons on this page take it (design system §1). nil = grey.
    var tint: Color? = nil
    var isFullWidth: Bool = true
    var scrollable: Bool = true
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content

    private var navigation: AnyView?
    private var scrollSelection: String?

    func pageNavigation<Bar: View>(selection: String, @ViewBuilder bar: () -> Bar) -> Self {
        var page = self
        page.navigation = AnyView(bar())
        page.scrollSelection = selection
        return page
    }

    public init(
        title: String,
        subtitle: String,
        symbol: String? = nil,
        tint: Color? = nil,
        isFullWidth: Bool = true,
        scrollable: Bool = true,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() },
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol ?? MainSection.allCases.first(where: { $0.title == title })?.symbolName
        self.tint = tint
        self.isFullWidth = isFullWidth
        self.scrollable = scrollable
        self.trailing = trailing()
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: UI.spaceMD) {
                PageHeader(title: title, subtitle: subtitle, symbol: symbol, tint: tint) {
                    trailing
                }
                if let navigation { navigation }
            }
            .frame(maxWidth: isFullWidth ? .infinity : UI.contentMaxWidth, alignment: .leading)
            .padding(.horizontal, isFullWidth ? 24 : 32)
            .padding(.top, 20)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity, alignment: isFullWidth ? .leading : .center)
            .background(UI.panelFill)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(UI.hairline)
                    .frame(height: 1)
            }

            if scrollable {
                ScrollView {
                    VStack(alignment: .leading, spacing: UI.sectionSpacing) {
                        content
                    }
                    .frame(minWidth: 0, maxWidth: isFullWidth ? .infinity : UI.contentMaxWidth, alignment: .leading)
                    .padding(.horizontal, isFullWidth ? 24 : 32)
                    .padding(.top, 20)
                    .padding(.bottom, 28)
                    .frame(maxWidth: .infinity, alignment: isFullWidth ? .leading : .center)
                }
                .id(scrollSelection)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    content
                }
                .frame(minWidth: 0, maxWidth: isFullWidth ? .infinity : UI.contentMaxWidth, maxHeight: .infinity, alignment: .topLeading)
                .padding(.horizontal, isFullWidth ? 24 : 32)
                .padding(.top, 20)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isFullWidth ? .topLeading : .top)
            }
        }
        .ignoresSafeArea(edges: .top)
        .pageBackground()
        .environment(\.pageTint, tint)
    }
}

private struct ModuleLeadSurface: ViewModifier {
    @Environment(\.pageTint) private var tint

    func body(content: Content) -> some View {
        content
            .padding(UI.spaceXL)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                let surface = RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous)
                surface.fill(UI.tileFill)
                if let tint { surface.fill(tint.opacity(0.055)) }
            }
            // The same hairline every other card has, so the most important surface isn't the only flat one.
            .overlay(RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous).strokeBorder(UI.hairline))
    }
}

private struct PageTintKey: EnvironmentKey {
    static let defaultValue: Color? = nil
}

public extension EnvironmentValues {
    /// The current page's colour; row icons use it (grey when nil).
    var pageTint: Color? {
        get { self[PageTintKey.self] }
        set { self[PageTintKey.self] = newValue }
    }
}

/// Groups supporting content without putting a second surface around charts or controls.
struct ModuleSection<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder let content: Content
    @Environment(\.pageTint) private var tint

    init(_ title: String, symbol: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: UI.spaceMD) {
            HStack(spacing: UI.spaceSM) {
                Image(systemName: symbol).foregroundStyle(tint ?? UI.iconGray).accessibilityHidden(true)
                Text(title).accessibilityAddTraits(.isHeader)
            }
            .font(UI.titleFont)
            .foregroundStyle(UI.textPrimary)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Makes the disclosure header one button while presenting a native disclosure to assistive technology.
struct FullWidthDisclosureStyle: DisclosureGroupStyle {
    let tooltip: String
    var headerPadding: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        func toggle() {
            withAnimation(reduceMotion ? nil : UI.Motion.quick) {
                configuration.isExpanded.toggle()
            }
        }

        return VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: UI.spaceSM) {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(UI.textSecondary)
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                    configuration.label
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(headerPadding)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .actionTooltip(tooltip)
            .accessibilityRepresentation {
                DisclosureGroup(isExpanded: configuration.$isExpanded) {
                    EmptyView()
                } label: {
                    configuration.label
                        .accessibilityElement(children: .combine)
                        .accessibilityAction { toggle() }
                }
                .disclosureGroupStyle(.automatic)
            }

            if configuration.isExpanded {
                configuration.content
            }
        }
    }
}

/// Exposes the current setting while keeping its less frequent controls within reach.
struct ModuleDisclosure<Content: View>: View {
    let title: String
    let symbol: String
    let summary: String
    @ViewBuilder let content: Content
    @State private var expanded = false
    @Environment(\.pageTint) private var tint

    init(_ title: String, symbol: String, summary: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.summary = summary
        self.content = content()
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: UI.spaceMD) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, UI.spaceMD)
                .padding(.bottom, UI.spaceMD)
        } label: {
            // Same tinted symbol as ModuleSection headers; the summary is often words, so tabular digits, not mono.
            let label = Label {
                Text(title)
            } icon: {
                Image(systemName: symbol).foregroundStyle(tint ?? UI.iconGray)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: UI.spaceMD) {
                    label.font(UI.bodyMediumFont)
                    Spacer(minLength: UI.spaceSM)
                    Text(summary).font(UI.secondaryFont.monospacedDigit()).foregroundStyle(UI.textSecondary)
                }
                VStack(alignment: .leading, spacing: 3) {
                    label.font(UI.bodyMediumFont)
                    Text(summary).font(UI.secondaryFont.monospacedDigit()).foregroundStyle(UI.textSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .disclosureGroupStyle(FullWidthDisclosureStyle(
            tooltip: (expanded ? "Collapse " : "Expand ") + title.prefix(1).lowercased() + title.dropFirst(),
            headerPadding: UI.spaceMD
        ))
        .cardSurface()      // the same 12 pt card with a hairline as the sections beside it
    }
}

/// A titled section: Apple HIG sentence-case semibold title above one grouped panel.
public struct SectionCard<Content: View>: View {
    let title: String?
    let symbol: String?
    let footer: String?
    let fillHeight: Bool
    @ViewBuilder var content: Content
    @Environment(\.pageTint) private var tint

    /// `symbol`: a tinted icon before the title, the same header as ModuleSection.
    public init(title: String? = nil, symbol: String? = nil, footer: String? = nil, fillHeight: Bool = false,
                @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.footer = footer
        self.fillHeight = fillHeight
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: UI.spaceMD) {
            if let title {
                HStack(spacing: UI.spaceSM) {
                    if let symbol {
                        Image(systemName: symbol).foregroundStyle(tint ?? UI.iconGray).accessibilityHidden(true)
                    }
                    Text(title).accessibilityAddTraits(.isHeader)
                }
                .font(UI.titleFont)
                .foregroundStyle(UI.textPrimary)
            }
            content
            if let footer {
                Text(footer)
                    .font(UI.secondaryFont)
                    .foregroundStyle(UI.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(UI.cardPadding)
        .frame(maxWidth: .infinity, maxHeight: fillHeight ? .infinity : nil, alignment: .topLeading)
        .cardSurface()
    }
}

/// A module or preference on/off switch, shared across page headers and
/// settings rows so the label, tooltip, accessibility name, and native switch
/// treatment stay consistent.
public struct ModuleSwitch: View {
    let label: String
    @Binding var isOn: Bool
    let tooltip: String?

    public init(_ label: String, isOn: Binding<Bool>, tooltip: String? = nil) {
        self.label = label
        self._isOn = isOn
        self.tooltip = tooltip
    }

    public var body: some View {
        Toggle(label, isOn: $isOn)
            .labelsHidden()
            .toggleStyle(LokiSwitchToggleStyle())
            .actionTooltip(tooltip ?? "Turn \(label) on or off")
            .accessibilityLabel(label)
    }
}

/// First card on every module page: what the module is doing right now and
/// its one main action. `live` holds content shown only while it's active
/// (level meter, countdown, transcript) — nothing decorative at rest.
public struct ModuleStatusCard<Object: View, Actions: View, Live: View>: View {
    let title: String
    let detail: String
    @ViewBuilder var object: Object
    @ViewBuilder var actions: Actions
    @ViewBuilder var live: Live

    /// `object` is the module's v2 object (its key, its cup): its form is the
    /// module's state, as in the menu bar popover.
    public init(title: String, detail: String,
                @ViewBuilder object: () -> Object,
                @ViewBuilder actions: () -> Actions = { EmptyView() },
                @ViewBuilder live: () -> Live = { EmptyView() }) {
        self.title = title
        self.detail = detail
        self.object = object()
        self.actions = actions()
        self.live = live()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: UI.rowSpacing) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: UI.rowSpacing) {
                    summary
                    Spacer(minLength: 8)
                    HStack(spacing: UI.spaceSM) { actions }.fixedSize()
                }
                VStack(alignment: .leading, spacing: UI.spaceMD) {
                    summary
                    HStack(spacing: UI.spaceSM) { actions }
                }
            }
            live
        }
        .padding(UI.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    private var summary: some View {
        HStack(spacing: UI.spaceMD) {
            object.accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(UI.titleFont.monospacedDigit())
                    .foregroundStyle(UI.textPrimary)
                Text(detail).font(UI.secondaryFont.monospacedDigit())
                    .foregroundStyle(UI.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Keep every destination available when a segmented control outgrows its window.
struct PageTabs<Item: Identifiable & Hashable>: View {
    let label: String
    let items: [Item]
    @Binding var selection: Item
    let title: (Item) -> String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            picker.pickerStyle(.segmented).tint(UI.nativeSegmentTint).fixedSize()
            HStack(spacing: UI.spaceSM) {
                Text("View").foregroundStyle(UI.textSecondary)
                picker.pickerStyle(.menu)
            }
        }
        .accessibilityLabel(label)
        .actionTooltip(label)
    }

    private var picker: some View {
        Picker(label, selection: $selection) {
            ForEach(items) { item in
                Text(title(item)).monospacedDigit().tag(item)
            }
        }
        .labelsHidden()
    }
}

/// Single-choice pills (tones, durations): the selected one is a solid
/// light pill, the rest quiet.
public struct ChoicePills<Item: Identifiable>: View {
    let items: [Item]
    let title: (Item) -> String
    let icon: ((Item) -> String?)?
    let isSelected: (Item) -> Bool
    let select: (Item) -> Void
    let tooltip: ((Item) -> String)?
    let accessibilityTitle: ((Item) -> String)?

    public init(
        _ items: [Item],
        title: @escaping (Item) -> String,
        icon: ((Item) -> String?)? = nil,
        isSelected: @escaping (Item) -> Bool,
        select: @escaping (Item) -> Void,
        tooltip: ((Item) -> String)? = nil,
        accessibilityTitle: ((Item) -> String)? = nil   // spoken name when the pill shows a short form ("15m")
    ) {
        self.items = items
        self.title = title
        self.icon = icon
        self.isSelected = isSelected
        self.select = select
        self.tooltip = tooltip
        self.accessibilityTitle = accessibilityTitle
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// v2: a recessed track; the chosen option is a raised key in it.
    public var body: some View {
        HStack(spacing: 2) {
            ForEach(items) { item in
                let selected = isSelected(item)
                Button {
                    select(item)
                } label: {
                    HStack(spacing: 4.5) {
                        if let iconName = icon?(item) {
                            Image(systemName: iconName)
                                .font(.system(size: 11, weight: selected ? .semibold : .medium))
                                .imageScale(.small)
                        }
                        Text(title(item))
                            .font(.system(size: 12, weight: selected ? .semibold : .medium).monospacedDigit())
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)       // track 8 − 2 pt inset
                                .fill(UI.selectedSegmentFill)
                                .shadow(color: UI.keyLedge, radius: 1, x: 0, y: 1)   // the key's side
                                .transition(.opacity.combined(with: .scale(scale: 0.95)))
                        }
                    }
                    .foregroundStyle(selected ? UI.selectedSegmentText : UI.textSecondary)
                    .contentShape(Rectangle())
                    .animation(reduceMotion ? nil : UI.Motion.standard, value: selected)
                }
                .buttonStyle(ScalePressButtonStyle())
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityLabel(accessibilityTitle?(item) ?? title(item))
                .actionTooltip(tooltip?(item) ?? "", enabled: tooltip != nil)
            }
        }
        .padding(2)
        .insetWell(cornerRadius: 8)
    }
}

/// Full-width row hover highlight modifier so wide rows clearly connect left
/// labels/icons to right-aligned switches and actions.
private struct InteractiveRowHoverModifier: ViewModifier {
    let horizontalInset: CGFloat
    let verticalInset: CGFloat
    let cornerRadius: CGFloat

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, horizontalInset)
            .padding(.vertical, verticalInset)
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(isHovered ? UI.hoverFill : Color.clear)
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(isHovered ? UI.controlBorder : Color.clear, lineWidth: 0.75)
                    )
            }
            .padding(.horizontal, -horizontalInset)
            .padding(.vertical, -verticalInset)
            .contentShape(Rectangle())
            .onHover { hovering in
                withAnimation(reduceMotion ? nil : UI.Motion.quick) {
                    isHovered = hovering
                }
            }
    }
}

public extension View {
    /// Highlights a full-width row on pointer hover without shifting layout geometry.
    func interactiveRowHover(
        horizontalInset: CGFloat = 8,
        verticalInset: CGFloat = 4,
        cornerRadius: CGFloat = UI.controlRadius
    ) -> some View {
        modifier(
            InteractiveRowHoverModifier(
                horizontalInset: horizontalInset,
                verticalInset: verticalInset,
                cornerRadius: cornerRadius
            )
        )
    }
}

/// Standard settings row: leading icon, label, optional inline `ⓘ` tooltip badge, and trailing control.
public struct IconRow<Control: View>: View {
    let icon: String
    let label: String
    let info: String?
    @ViewBuilder var control: Control

    @State private var isHovered = false
    @Environment(\.pageTint) private var pageTint
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(icon: String, label: String, info: String? = nil, @ViewBuilder control: () -> Control) {
        self.icon = icon
        self.label = label
        self.info = info
        self.control = control()
    }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: UI.rowSpacing) {
                rowLabel.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 12)
                control.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 10) {
                rowLabel
                control.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .frame(minHeight: 28)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isHovered ? UI.hoverFill : Color.clear)
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(isHovered ? UI.controlBorder : Color.clear, lineWidth: 0.75)
                )
        }
        .padding(.horizontal, -8)
        .padding(.vertical, -4)
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : UI.Motion.quick) {
                isHovered = hovering
            }
        }
    }
    private var rowLabel: some View {
        HStack(spacing: UI.rowSpacing) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .imageScale(.medium)
                .foregroundStyle(pageTint ?? UI.iconGray)
                .frame(width: 20, alignment: .center)
            HStack(spacing: 5) {
                Text(label)
                    .font(UI.bodyFont)
                    .foregroundStyle(UI.textPrimary)
                if let info { InfoBadge(text: info) }
            }
        }
    }

}

/// Shared interaction feedback store for hover states and inline delete confirmations
/// across all Loki modules (`Prompts`, `Clipboard`, `Writing`, `Voice`, `Keep Awake`, `Windows`, `Models`, `Settings`).
@Observable
@MainActor
public final class ActionFeedbackStore {
    public static let shared = ActionFeedbackStore()

    public var hoveredKey: String? = nil
    public var confirmingKey: String? = nil
    public var confirmTimeoutSeconds: Double = 5.0
    private var confirmDismissTask: Task<Void, Never>?

    private init() {}

    public func isConfirming(_ key: String) -> Bool {
        confirmingKey == key
    }

    public func requestConfirm(_ key: String) {
        confirmDismissTask?.cancel()
        confirmingKey = key
        let timeout = confirmTimeoutSeconds
        confirmDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled, let self, self.confirmingKey == key else { return }
            withAnimation(UI.Motion.quick) {
                self.confirmingKey = nil
            }
        }
    }

    public func cancelConfirm(_ key: String? = nil) {
        if key == nil || confirmingKey == key {
            confirmDismissTask?.cancel()
            confirmDismissTask = nil
            confirmingKey = nil
        }
    }
}

public enum TooltipPlacement: Sendable {
    case top
    case trailing
}

public extension View {
    /// Shows a crisp floating tooltip bubble after a deliberate hover and
    /// tracks `hoverId` in `ActionFeedbackStore`.
    func actionTooltip(
        _ text: String,
        hoverId: String? = nil,
        enabled: Bool = true,
        placement: TooltipPlacement = .top
    ) -> some View {
        overlay(
            InfoHoverOverlay(text: text, hoverId: hoverId, enabled: enabled, placement: placement)
                .allowsHitTesting(false)
        )
        .accessibilityHint(text)
    }
}

/// Tactile 26x26 action icon button with instant hover surface pill, semantic
/// destructive red hover state, loading spinner swap, press scale (0.96), and
/// floating tooltip bubble.
public struct ActionIconButton: View {
    let id: String
    let symbol: String
    let label: String
    var tint: Color = UI.textSecondary
    var isActive: Bool = false
    var isDestructive: Bool = false
    var isLoading: Bool = false
    let action: () -> Void

    @Bindable private var feedback = ActionFeedbackStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        id: String,
        symbol: String,
        label: String,
        tint: Color = UI.textSecondary,
        isActive: Bool = false,
        isDestructive: Bool = false,
        isLoading: Bool = false,
        action: @escaping () -> Void
    ) {
        self.id = id
        self.symbol = symbol
        self.label = label
        self.tint = tint
        self.isActive = isActive
        self.isDestructive = isDestructive
        self.isLoading = isLoading
        self.action = action
    }

    public var body: some View {
        let hovered = feedback.hoveredKey == id
        let fgColor: Color = {
            if isDestructive && hovered { return UI.stateError }
            if isActive { return tint }
            if hovered { return UI.textPrimary }
            return tint
        }()
        let bgFill: Color = {
            guard hovered else { return .clear }
            return isDestructive ? UI.stateError.opacity(0.14) : UI.surfaceRaised
        }()
        let borderColor: Color = {
            guard hovered else { return .clear }
            return isDestructive ? UI.stateError.opacity(0.28) : UI.controlBorder
        }()

        Button {
            InfoTooltipPanel.shared.dismissAll()
            action()
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(bgFill)
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 1)
                if isLoading {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(fgColor)
                        .scaleEffect(isActive && !reduceMotion ? 1.06 : 1.0)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .frame(width: 26, height: 26)
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : UI.Motion.instant, value: hovered)
            .animation(reduceMotion ? nil : UI.Motion.quick, value: symbol)
            .animation(reduceMotion ? nil : UI.Motion.quick, value: isActive)
            .animation(reduceMotion ? nil : UI.Motion.quick, value: isLoading)
        }
        .buttonStyle(ScalePressButtonStyle())
        .disabled(isLoading)
        .actionTooltip(label, hoverId: id, enabled: !isLoading)
        .accessibilityLabel(label)
    }
}

/// Unified liquid-glass transient status / undo banner with a 5-second visual
/// countdown hairline, top-edge specular rim, optional action pill (`Undo`),
/// and smooth asymmetric slide + fade transitions.
/// A wait that names its work ("Reading battery…"). Shows nothing for the first
/// 2 s, so a quick read never flashes a spinner, then fades in a small spinner
/// and label. It always takes its space, so nothing below jumps when it appears.
public struct LoadingRow: View {
    let work: String
    @State private var visible = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(_ work: String) { self.work = work }

    public var body: some View {
        HStack(spacing: UI.spaceSM) {
            ProgressView().controlSize(.small)
            Text(work).font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
        }
        .opacity(visible ? 1 : 0)
        .animation(reduceMotion ? nil : UI.Motion.quick, value: visible)
        .accessibilityElement(children: .combine)
        .task {
            try? await Task.sleep(for: .seconds(2))
            visible = true
        }
    }
}

public struct AutoDismissBanner: View {
    let id: String
    let icon: String
    let tint: Color
    let message: String
    var actionTitle: String? = nil
    var actionTooltip: String? = nil
    var durationSeconds: Double = 5.0
    var onAction: (() -> Void)? = nil
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let startDate = Date()

    public init(
        id: String,
        icon: String,
        tint: Color = UI.lokiGreen,
        message: String,
        actionTitle: String? = nil,
        actionTooltip: String? = nil,
        durationSeconds: Double = 5.0,
        onAction: (() -> Void)? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.id = id
        self.icon = icon
        self.tint = tint
        self.message = message
        self.actionTitle = actionTitle
        self.actionTooltip = actionTooltip
        self.durationSeconds = durationSeconds
        self.onAction = onAction
        self.onDismiss = onDismiss
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous)
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
            Text(message)
                .font(UI.bodyMediumFont)
                .foregroundStyle(UI.textPrimary)
            Spacer()
            if let actionTitle, let onAction {
                Button(actionTitle) {
                    onAction()
                }
                .buttonStyle(PanelButtonStyle())
                .actionTooltip(actionTooltip ?? actionTitle, hoverId: "\(id).action")
            }
            ActionIconButton(
                id: "\(id).dismiss",
                symbol: "xmark",
                label: "Dismiss notification"
            ) {
                onDismiss()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(shape.fill(self.tint.opacity(0.08)))
        .background(shape.fill(UI.surfaceRaised))
        .overlay(alignment: .bottomLeading) {
            if !reduceMotion && durationSeconds > 0 {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                    let elapsed = context.date.timeIntervalSince(startDate)
                    let remaining = max(0.0, min(1.0, 1.0 - (elapsed / durationSeconds)))
                    GeometryReader { geo in
                        Rectangle()
                            .fill(self.tint.opacity(0.55))
                            .frame(width: geo.size.width * remaining, height: 1.5)
                    }
                    .frame(height: 1.5)
                }
                .allowsHitTesting(false)
            }
        }
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(self.tint.opacity(0.28), lineWidth: 1)
        )
        .overlay(alignment: .top) {
            shape.strokeBorder(
                LinearGradient(
                    colors: [UI.rimTop, .clear],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 1
            )
            .allowsHitTesting(false)
        }
        .transition(
            .asymmetric(
                insertion: .move(edge: .top).combined(with: .opacity),
                removal: .opacity.combined(with: .scale(scale: 0.98))
            )
        )
    }
}

/// Two-step inline delete confirmation button: renders a quiet `ActionIconButton`
/// at rest (highlighting red with a tooltip on hover), and when clicked smoothly
/// morphs into `[Delete] [Cancel]` pills in place so no item is ever deleted by accident.
public struct InlineConfirmDeleteButton: View {
    let id: String
    var symbol: String = "xmark"
    var tooltip: String = "Delete"
    var confirmLabel: String = "Delete"
    var confirmTooltip: String = "Confirm delete"
    let onConfirm: () -> Void

    @Bindable private var feedback = ActionFeedbackStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        id: String,
        symbol: String = "xmark",
        tooltip: String = "Delete",
        confirmLabel: String = "Delete",
        confirmTooltip: String = "Confirm delete",
        onConfirm: @escaping () -> Void
    ) {
        self.id = id
        self.symbol = symbol
        self.tooltip = tooltip
        self.confirmLabel = confirmLabel
        self.confirmTooltip = confirmTooltip
        self.onConfirm = onConfirm
    }

    public var body: some View {
        let confirming = feedback.confirmingKey == id
        HStack(spacing: 4) {
            if confirming {
                Button(confirmLabel) {
                    InfoTooltipPanel.shared.dismissAll()
                    withAnimation(reduceMotion ? nil : UI.Motion.quick) {
                        feedback.cancelConfirm(id)
                        onConfirm()
                    }
                }
                .buttonStyle(PanelButtonStyle(isDestructive: true))
                .actionTooltip(confirmTooltip, hoverId: "\(id).confirm")
                .accessibilityLabel(confirmTooltip)
                .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .trailing)))

                Button("Cancel") {
                    InfoTooltipPanel.shared.dismissAll()
                    withAnimation(reduceMotion ? nil : UI.Motion.quick) {
                        feedback.cancelConfirm(id)
                    }
                }
                .buttonStyle(PanelButtonStyle())
                .actionTooltip("Cancel", hoverId: "\(id).cancel")
                .accessibilityLabel("Cancel delete")
                .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .trailing)))
            } else {
                ActionIconButton(
                    id: id,
                    symbol: symbol,
                    label: tooltip,
                    isDestructive: true
                ) {
                    withAnimation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.0)) {
                        feedback.requestConfirm(id)
                    }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.95)))
            }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.0), value: confirming)
    }
}

/// Tooltip badge (`ⓘ`) that opens a non-activating floating bubble after a deliberate hover.
public struct InfoBadge: View {
    let text: String

    public init(text: String) {
        self.text = text
    }

    public var body: some View {
        Image(systemName: "info.circle")
            .font(.system(size: 12, weight: .regular))
            .foregroundStyle(UI.textTertiary)
            .frame(width: 18, height: 18)
            .contentShape(Rectangle())
            .overlay(InfoHoverOverlay(text: text, hoverId: nil, enabled: true))
            .accessibilityLabel("Info: \(text)")
    }
}

private struct InfoHoverOverlay: NSViewRepresentable {
    let text: String
    var hoverId: String? = nil
    var enabled: Bool = true
    var placement: TooltipPlacement = .top

    func makeNSView(context: Context) -> InfoHoverNSView {
        let view = InfoHoverNSView()
        view.infoText = text
        view.hoverId = hoverId
        view.enabled = enabled
        view.placement = placement
        view.installTrackingArea()
        return view
    }

    func updateNSView(_ nsView: InfoHoverNSView, context: Context) {
        let changed = nsView.infoText != text || nsView.hoverId != hoverId
            || nsView.enabled != enabled || nsView.placement != placement
        let previousHoverId = nsView.hoverId
        if changed { nsView.configurationWillChange(previousHoverId: previousHoverId) }
        nsView.infoText = text
        nsView.hoverId = hoverId
        nsView.enabled = enabled
        nsView.placement = placement
    }
}

private final class InfoHoverNSView: NSView {
    var infoText: String = ""
    var hoverId: String? = nil
    var enabled: Bool = true
    var placement: TooltipPlacement = .top
    private var trackingArea: NSTrackingArea?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        installTrackingArea()
    }

    func installTrackingArea() {
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard enabled else { return }
        let text = infoText
        let hid = hoverId
        let place = placement
        MainActor.assumeIsolated {
            if let hid {
                ActionFeedbackStore.shared.hoveredKey = hid
            }
            InfoTooltipPanel.shared.show(text: text, from: self, placement: place)
        }
    }

    func configurationWillChange(previousHoverId: String?) {
        MainActor.assumeIsolated {
            if let previousHoverId, ActionFeedbackStore.shared.hoveredKey == previousHoverId {
                ActionFeedbackStore.shared.hoveredKey = nil
            }
            InfoTooltipPanel.shared.hide(from: self)
        }
    }

    override func mouseExited(with event: NSEvent) {
        let hid = hoverId
        MainActor.assumeIsolated {
            if let hid, ActionFeedbackStore.shared.hoveredKey == hid {
                ActionFeedbackStore.shared.hoveredKey = nil
            }
            InfoTooltipPanel.shared.hide(from: self)
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            let hid = hoverId
            MainActor.assumeIsolated {
                if let hid, ActionFeedbackStore.shared.hoveredKey == hid {
                    ActionFeedbackStore.shared.hoveredKey = nil
                }
                InfoTooltipPanel.shared.hide(from: self)
            }
        }
    }
}

@MainActor
public final class InfoTooltipPanel {
    public static let shared = InfoTooltipPanel()
    private static let hoverDelay: TimeInterval = 0.7
    private var bubbleHost: TooltipHostingView?
    private weak var activeOwner: NSView?
    private weak var ownerWindow: NSWindow?
    private var showWorkItem: DispatchWorkItem?
    private var clickMonitors: [Any] = []
    private var lifecycleObservers: [NSObjectProtocol] = []

    public func show(text: String, from anchorView: NSView, placement: TooltipPlacement = .top) {
        showWorkItem?.cancel()
        guard !text.isEmpty, let window = anchorView.window else {
            dismissAll()
            return
        }
        activeOwner = anchorView
        ownerWindow = window
        installClickMonitorsIfNeeded()
        installLifecycleObservers(for: window)
        bubbleHost?.removeFromSuperview()
        bubbleHost = nil
        let work = DispatchWorkItem { [weak self, weak anchorView, weak window] in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard let anchorView, let window,
                      self.activeOwner === anchorView, self.ownerWindow === window,
                      self.isEligible(anchorView, in: window) else {
                    self.dismissAll()
                    return
                }
                self.presentNow(text: text, from: anchorView, placement: placement, animateEntrance: true)
            }
        }
        showWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hoverDelay, execute: work)
    }

    private func presentNow(text: String, from anchorView: NSView, placement: TooltipPlacement, animateEntrance: Bool) {
        guard let window = anchorView.window, ownerWindow === window,
              let contentView = window.contentView, isEligible(anchorView, in: window) else {
            dismissAll()
            return
        }
        // NSHostingView reconciles its own subviews and can discard an
        // unmanaged bubble. Mount above it in the same window's AppKit frame.
        let container = contentView.superview ?? contentView
        let appearance = MainWindowModel.shared.appearance
        let scheme: ColorScheme? = appearance == .light ? .light : (appearance == .dark ? .dark : nil)
        let font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        let singleLineWidth = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        let isCompact = singleLineWidth <= 240 && !text.contains("\n")
        let textWidth: CGFloat? = isCompact ? nil : min(240, max(140, singleLineWidth + 8))

        let hosting = TooltipHostingView(rootView: AnyView(
            InfoTooltipBubble(text: text, textWidth: textWidth, isCompact: isCompact)
                .preferredColorScheme(scheme)
        ))
        hosting.appearance = appearance.nsAppearance
        hosting.setAccessibilityElement(false)
        hosting.setAccessibilityChildren([])
        hosting.layoutSubtreeIfNeeded()
        let fitting = hosting.fittingSize
        let anchorRect = anchorView.convert(anchorView.bounds, to: container)
        let available = container.bounds.insetBy(dx: 8, dy: 8)
        let size = NSSize(
            width: min(max(36, fitting.width), max(1, available.width)),
            height: min(max(26, fitting.height), max(1, available.height))
        )
        hosting.frame = NSRect(origin: .zero, size: size)

        var x: CGFloat
        var y: CGFloat
        switch placement {
        case .trailing:
            x = round(anchorRect.maxX + 6)
            if x + size.width > available.maxX {
                x = round(anchorRect.midX - size.width / 2)
            }
            y = round(anchorRect.midY - size.height / 2)
        case .top:
            x = round(anchorRect.midX - size.width / 2)
            if container.isFlipped {
                y = round(anchorRect.minY - size.height - 3)
                if y < available.minY { y = round(anchorRect.maxY + 3) }
            } else {
                y = round(anchorRect.maxY + 3)
                if y + size.height > available.maxY {
                    y = round(anchorRect.minY - size.height - 3)
                }
            }
        }
        x = max(available.minX, min(x, available.maxX - size.width))
        y = max(available.minY, min(y, available.maxY - size.height))
        let targetFrame = NSRect(x: x, y: y, width: size.width, height: size.height)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animateEntrance && !reduceMotion {
            hosting.alphaValue = 0
            let startFrame = placement == .trailing
                ? targetFrame.offsetBy(dx: -3, dy: 0)
                : targetFrame.offsetBy(dx: 0, dy: -2)
            hosting.frame = startFrame
            container.addSubview(hosting, positioned: .above, relativeTo: nil)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                hosting.animator().alphaValue = 1
                hosting.animator().frame = targetFrame
            }
        } else {
            hosting.alphaValue = 1
            hosting.frame = targetFrame
            container.addSubview(hosting, positioned: .above, relativeTo: nil)
        }
        bubbleHost = hosting
    }

    public func hide(from owner: NSView) {
        guard activeOwner === owner else { return }
        dismissAll()
    }

    public func dismissAll() {
        showWorkItem?.cancel()
        showWorkItem = nil
        activeOwner = nil
        ownerWindow = nil
        bubbleHost?.removeFromSuperview()
        bubbleHost = nil
        removeClickMonitors()
        removeLifecycleObservers()
    }

    private func installClickMonitorsIfNeeded() {
        guard clickMonitors.isEmpty else { return }
        let events: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] _ in
            Task { @MainActor in self?.dismissAll() }
        }) {
            clickMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: events, handler: { [weak self] event in
            Task { @MainActor in self?.dismissAll() }
            return event
        }) {
            clickMonitors.append(local)
        }
    }

    private func removeClickMonitors() {
        for monitor in clickMonitors { NSEvent.removeMonitor(monitor) }
        clickMonitors.removeAll()
    }

    private func installLifecycleObservers(for window: NSWindow) {
        removeLifecycleObservers()
        let center = NotificationCenter.default
        for name in [NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification] {
            lifecycleObservers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.dismissAll() }
            })
        }
        lifecycleObservers.append(center.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                if window?.occlusionState.contains(.visible) != true { self?.dismissAll() }
            }
        })
        lifecycleObservers.append(center.addObserver(
            forName: NSApplication.didHideNotification, object: NSApp, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismissAll() }
        })
        lifecycleObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismissAll() }
        })
        lifecycleObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                guard let self, let window else { return }
                // Nonactivating popovers intentionally remain over the host app.
                if !(window is NSPanel) { self.dismissAll() }
            }
        })
    }

    private func removeLifecycleObservers() {
        for observer in lifecycleObservers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        lifecycleObservers.removeAll()
    }

    private func isEligible(_ anchor: NSView, in window: NSWindow) -> Bool {
        guard anchor.window === window, anchor.superview != nil,
              window.isVisible, !window.isMiniaturized,
              window.occlusionState.contains(.visible) else { return false }
        if !(window is NSPanel), !NSApp.isActive { return false }
        let screenPoint = NSEvent.mouseLocation
        let windowPoint = window.convertPoint(fromScreen: screenPoint)
        let localPoint = anchor.convert(windowPoint, from: nil)
        guard anchor.bounds.contains(localPoint) else { return false }
        return NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0) == window.windowNumber
    }
}

private final class TooltipHostingView: NSHostingView<AnyView> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct InfoTooltipBubble: View {
    let text: String
    let textWidth: CGFloat?
    var isCompact: Bool = true

    var body: some View {
        Group {
            if isCompact {
                Text(text)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(UI.textPrimary)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
            } else {
                Text(text)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(UI.textPrimary)
                    .lineSpacing(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: textWidth, alignment: .leading)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: isCompact ? 7 : 9, style: .continuous)
                .fill(UI.surfaceRaised)
        )
        .overlay(
            RoundedRectangle(cornerRadius: isCompact ? 7 : 9, style: .continuous)
                .strokeBorder(
                    LinearGradient(colors: [UI.rimTop, UI.controlBorder], startPoint: .top, endPoint: .bottom),
                    lineWidth: 1
                )
        )
        .padding(3)
    }
}

/// Hairline between panel rows. Full-width by default (`inset: 0`); pass
/// `inset: 30` when separating consecutive `IconRow` items so the line
/// aligns with the row text.
public struct PanelDivider: View {
    var inset: CGFloat = 0

    public init(inset: CGFloat = 0) {
        self.inset = inset
    }

    public var body: some View {
        Rectangle()
            .fill(UI.hairline)
            .frame(height: 1)
            .padding(.leading, inset)
    }
}

/// Full-bleed Loki horned-helmet mark: spans `x: 6..94, y: 4..96` of the
/// 100x100 canvas (no outer ring shrinking the glyph) with bold, thick plates
/// so it is large and immediately recognizable in the 20pt menu bar, 28pt
/// sidebar, 16pt buttons, and 1024px Dock icon.
public struct LokiMark: View {
    let color: Color
    var showRing: Bool = false

    public init(color: Color = UI.lokiGreen, showRing: Bool = false) {
        self.color = color
        self.showRing = showRing
    }

    public var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) / 100
            context.scaleBy(x: scale, y: scale)

            // Map the helm's natural coordinates (x: 18..82, y: 13..89) to
            // fill the full 100x100 canvas (x: 6..94, y: 4..96).
            func pt(_ gx: CGFloat, _ gy: CGFloat) -> CGPoint {
                let nx = 50.0 + (gx - 50.0) * 1.42
                let ny = 50.0 + (gy - 51.0) * 1.22
                return CGPoint(x: nx, y: ny)
            }

            func addSymmetric(_ build: (_ x: (CGFloat) -> CGFloat) -> Path) -> Path {
                var combined = Path()
                combined.addPath(build { $0 })
                combined.addPath(build { 100.0 - $0 })
                return combined
            }

            // 1. Bold sweeping horns + inward-hooked tips
            let horns = addSymmetric { x in
                var p = Path()
                p.move(to: pt(x(31), 58))
                p.addCurve(
                    to: pt(x(21), 16),
                    control1: pt(x(18), 45),
                    control2: pt(x(16), 26)
                )
                p.addCurve(
                    to: pt(x(29), 13),
                    control1: pt(x(23), 13.5),
                    control2: pt(x(26.5), 13)
                )
                p.addCurve(
                    to: pt(x(40.5), 54),
                    control1: pt(x(27.5), 28),
                    control2: pt(x(32.5), 43)
                )
                p.closeSubpath()

                // Bold inward-hooked tip blade
                p.move(to: pt(x(30.5), 14))
                p.addCurve(
                    to: pt(x(42), 34.5),
                    control1: pt(x(36.5), 17.5),
                    control2: pt(x(40.5), 26)
                )
                p.addCurve(
                    to: pt(x(29.5), 23.5),
                    control1: pt(x(37.5), 30.5),
                    control2: pt(x(33), 26.5)
                )
                p.closeSubpath()
                return p
            }

            // 2. Central forehead shield
            var dome = Path()
            dome.move(to: pt(50, 52))
            dome.addCurve(
                to: pt(40.5, 38.5),
                control1: pt(45, 48.5),
                control2: pt(41, 43.5)
            )
            dome.addCurve(
                to: pt(50, 36),
                control1: pt(43.5, 36.8),
                control2: pt(46.8, 36)
            )
            dome.addCurve(
                to: pt(59.5, 38.5),
                control1: pt(53.2, 36),
                control2: pt(56.5, 36.8)
            )
            dome.addCurve(
                to: pt(50, 52),
                control1: pt(59, 43.5),
                control2: pt(55, 48.5)
            )
            dome.closeSubpath()

            // 3. Bold V-chevron nose spear
            var nose = Path()
            nose.move(to: pt(39, 52))
            nose.addLine(to: pt(50, 61))
            nose.addLine(to: pt(61, 52))
            nose.addLine(to: pt(50, 77))
            nose.closeSubpath()

            // 4. Consolidated bold cheek & jaw guards
            let cheeks = addSymmetric { x in
                var c = Path()
                c.move(to: pt(x(29.5), 61.5))
                c.addCurve(
                    to: pt(x(41), 58),
                    control1: pt(x(33.5), 61),
                    control2: pt(x(37.5), 59.5)
                )
                c.addLine(to: pt(x(46), 71))
                c.addCurve(
                    to: pt(x(34.5), 67.5),
                    control1: pt(x(41.5), 66.5),
                    control2: pt(x(37), 65.5)
                )
                c.addLine(to: pt(x(45), 89))
                c.addLine(to: pt(x(39), 89))
                c.addCurve(
                    to: pt(x(28.5), 66),
                    control1: pt(x(34), 80),
                    control2: pt(x(30), 72)
                )
                c.closeSubpath()
                return c
            }

            context.fill(horns, with: .color(color))
            context.fill(dome, with: .color(color))
            context.fill(nose, with: .color(color))
            context.fill(cheeks, with: .color(color))
        }
    }
}

/// Full-bleed sidebar app mark (vibrant emerald helm with adaptable size).
public struct LokiAppBadge: View {
    var size: CGFloat = 22
    var color: Color = UI.lokiGreen

    public init(size: CGFloat = 22, color: Color = UI.lokiGreen) {
        self.size = size
        self.color = color
    }

    public var body: some View {
        LokiMark(color: color)
            .frame(width: size, height: size)
    }
}

/// Flat status dot — emerald when active, muted when idle (or red when `isErrorWhenOff` is true).
public struct StatusDot: View {
    let isOn: Bool
    var isErrorWhenOff: Bool = false

    public init(isOn: Bool, isErrorWhenOff: Bool = false) {
        self.isOn = isOn
        self.isErrorWhenOff = isErrorWhenOff
    }

    public var body: some View {
        Circle()
            .fill(isOn ? UI.lokiGreen : (isErrorWhenOff ? UI.stateError : UI.textTertiary.opacity(0.45)))
            .frame(width: 6.5, height: 6.5)
    }
}

/// Word- and punctuation-level LCS diffing between original and rewritten text.
/// Strikes through ONLY deleted/replaced tokens in the original string and
/// highlights ONLY added/updated tokens in the rewritten string.
public enum WordDiff {
    public struct Segment: Equatable, Sendable {
        public let text: String
        public let isChanged: Bool

        public init(text: String, isChanged: Bool) {
            self.text = text
            self.isChanged = isChanged
        }
    }

    private enum TokenKind {
        case word
        case whitespace
        case punctuation
    }

    private struct Token {
        let text: String
        let kind: TokenKind
    }

    private static func tokenize(_ input: String) -> [Token] {
        var tokens: [Token] = []
        var current = ""
        var currentKind: TokenKind?

        func kind(of ch: Character) -> TokenKind {
            if ch.isWhitespace { return .whitespace }
            if ch.isLetter || ch.isNumber || ch == "'" || ch == "’" { return .word }
            return .punctuation
        }

        for ch in input {
            let k = kind(of: ch)
            if k == .punctuation {
                if let ck = currentKind, !current.isEmpty {
                    tokens.append(Token(text: current, kind: ck))
                    current = ""
                    currentKind = nil
                }
                tokens.append(Token(text: String(ch), kind: .punctuation))
            } else if k == currentKind {
                current.append(ch)
            } else {
                if let ck = currentKind, !current.isEmpty {
                    tokens.append(Token(text: current, kind: ck))
                }
                current = String(ch)
                currentKind = k
            }
        }
        if let ck = currentKind, !current.isEmpty {
            tokens.append(Token(text: current, kind: ck))
        }
        return tokens
    }

    private struct DiffCacheKey: Hashable, Sendable {
        let original: String
        let corrected: String
    }

    private final class DiffCacheStorage: @unchecked Sendable {
        static let shared = DiffCacheStorage()
        private let lock = NSLock()
        private var map: [DiffCacheKey: (original: [Segment], corrected: [Segment])] = [:]
        private var order: [DiffCacheKey] = []
        private let capacity = 256

        func get(_ key: DiffCacheKey) -> (original: [Segment], corrected: [Segment])? {
            lock.lock()
            defer { lock.unlock() }
            return map[key]
        }

        func set(_ value: (original: [Segment], corrected: [Segment]), for key: DiffCacheKey) {
            lock.lock()
            defer { lock.unlock() }
            if map[key] == nil {
                if order.count >= capacity, let oldest = order.first {
                    order.removeFirst()
                    map.removeValue(forKey: oldest)
                }
                order.append(key)
            }
            map[key] = value
        }
    }

    /// Computes diff segments for `(original, corrected)` using token-level LCS.
    public static func diff(original: String, corrected: String) -> (original: [Segment], corrected: [Segment]) {
        let cacheKey = DiffCacheKey(original: original, corrected: corrected)
        if let cached = DiffCacheStorage.shared.get(cacheKey) {
            return cached
        }

        let origTokens = tokenize(original)
        let corrTokens = tokenize(corrected)

        let origNonWS = origTokens.enumerated().filter { $0.element.kind != .whitespace }
        let corrNonWS = corrTokens.enumerated().filter { $0.element.kind != .whitespace }

        let m = origNonWS.count
        let n = corrNonWS.count

        // Guard against pathological inputs (> 500 tokens): fall back to whole-string diff
        if m > 500 || n > 500 {
            let changed = original.trimmingCharacters(in: .whitespacesAndNewlines) != corrected.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallback = (
                original: [Segment(text: original, isChanged: changed)],
                corrected: [Segment(text: corrected, isChanged: changed)]
            )
            DiffCacheStorage.shared.set(fallback, for: cacheKey)
            return fallback
        }

        var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        if m > 0 && n > 0 {
            for i in stride(from: m - 1, through: 0, by: -1) {
                for j in stride(from: n - 1, through: 0, by: -1) {
                    if origNonWS[i].element.text == corrNonWS[j].element.text {
                        dp[i][j] = 1 + dp[i + 1][j + 1]
                    } else {
                        dp[i][j] = max(dp[i + 1][j], dp[i][j + 1])
                    }
                }
            }
        }

        var keptOrigIndices = Set<Int>()
        var keptCorrIndices = Set<Int>()
        var i = 0
        var j = 0
        while i < m && j < n {
            if origNonWS[i].element.text == corrNonWS[j].element.text {
                keptOrigIndices.insert(origNonWS[i].offset)
                keptCorrIndices.insert(corrNonWS[j].offset)
                i += 1
                j += 1
            } else if dp[i + 1][j] >= dp[i][j + 1] {
                i += 1
            } else {
                j += 1
            }
        }

        func coalesce(_ tokens: [Token], kept: Set<Int>) -> [Segment] {
            var segments: [Segment] = []
            for (idx, tok) in tokens.enumerated() {
                let changed: Bool
                if tok.kind == .whitespace {
                    changed = false
                } else {
                    changed = !kept.contains(idx)
                }
                if let last = segments.last, last.isChanged == changed {
                    segments[segments.count - 1] = Segment(text: last.text + tok.text, isChanged: changed)
                } else {
                    segments.append(Segment(text: tok.text, isChanged: changed))
                }
            }
            return segments
        }

        let computed = (
            original: coalesce(origTokens, kept: keptOrigIndices),
            corrected: coalesce(corrTokens, kept: keptCorrIndices)
        )
        DiffCacheStorage.shared.set(computed, for: cacheKey)
        return computed
    }

    /// Renders `original` with ONLY the removed/changed words struck through in red.
    public static func originalDiffAttributed(original: String, corrected: String, fontSize: CGFloat = 12) -> AttributedString {
        let segments = diff(original: original, corrected: corrected).original
        var result = AttributedString()
        for seg in segments {
            var part = AttributedString(seg.text)
            part.font = .system(size: fontSize, weight: seg.isChanged ? .medium : .regular)
            if seg.isChanged {
                part.foregroundColor = UI.diffRemoved
                part.strikethroughStyle = Text.LineStyle(pattern: .solid, color: UI.diffRemoved)
            } else {
                part.foregroundColor = UI.textSecondary
            }
            result.append(part)
        }
        return result
    }

    /// Renders `corrected` with ONLY the added/updated/fixed words highlighted in bold azure.
    public static func correctedDiffAttributed(original: String, corrected: String, fontSize: CGFloat = 12.5) -> AttributedString {
        let segments = diff(original: original, corrected: corrected).corrected
        var result = AttributedString()
        for seg in segments {
            var part = AttributedString(seg.text)
            if seg.isChanged {
                part.font = .system(size: fontSize, weight: .bold)
                part.foregroundColor = UI.diffAdded
                part.backgroundColor = UI.accent.opacity(0.18)
            } else {
                part.font = .system(size: fontSize, weight: .medium)
                part.foregroundColor = UI.textPrimary
            }
            result.append(part)
        }
        return result
    }
}

/// Styled dropdown pill matching `PanelButtonStyle` so menus never show
/// macOS's default bright-blue `NSPopUpButton` bezel.
public struct LokiDropdownPill<MenuContent: View>: View {
    @Environment(\.isEnabled) private var isEnabled
    let title: String
    @ViewBuilder var content: MenuContent

    public init(_ title: String, @ViewBuilder content: () -> MenuContent) {
        self.title = title
        self.content = content()
    }

    public var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(UI.textPrimary)
                .lineLimit(1)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(UI.textSecondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5.5)
        .background(
            Capsule(style: .continuous)
                .fill(UI.surfaceRaised)
        )
        .overlay(
            Capsule(style: .continuous)
                .stroke(UI.controlBorder, lineWidth: 1)
        )
        .background(Capsule(style: .continuous).fill(UI.keyLedge).offset(y: 1.5))
        .opacity(isEnabled ? 1.0 : 0.40)
        .overlay {
            Menu {
                content
            } label: {
                Text(title)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .opacity(0.015)
        }
        .fixedSize()
        .pointerCursor(isEnabled)
    }
}

/// Output language menu: Auto keeps the input's language; a fixed language is
/// strict (English means English only, even for Spanish input).
public struct LanguagePicker: View {
    @Binding var selection: String

    public init(selection: Binding<String>) {
        self._selection = selection
    }

    private var selectedTitle: String {
        OutputLanguage.choices.first(where: { $0.code == selection })?.name ?? "Auto (same as input)"
    }

    public var body: some View {
        LokiDropdownPill(selectedTitle) {
            ForEach(OutputLanguage.choices, id: \.code) { choice in
                Button {
                    selection = choice.code
                } label: {
                    if selection == choice.code {
                        Label(choice.name, systemImage: "checkmark")
                    } else {
                        Text(choice.name)
                    }
                }
            }
        }
    }
}

// MARK: - Previews

#if DEBUG
#Preview("Controls") {
    @Previewable @State var isOn = true
    @Previewable @State var choice = AppAppearance.allCases[0]
    VStack(alignment: .leading, spacing: 20) {
        HStack(spacing: 12) {
            Button("Default") {}.buttonStyle(PanelButtonStyle())
            Button("Primary") {}.buttonStyle(PanelButtonStyle(isPrimary: true))
            Button("Delete") {}.buttonStyle(PanelButtonStyle(isDestructive: true))
            Button("Disabled") {}.buttonStyle(PanelButtonStyle()).disabled(true)
            LokiDropdownPill("Menu") { Button("One") {}; Button("Two") {} }
        }
        HStack(spacing: 12) {
            Toggle("Switch", isOn: $isOn).toggleStyle(LokiSwitchToggleStyle()).labelsHidden()
            Toggle("Tinted", isOn: $isOn).toggleStyle(LokiSwitchToggleStyle(tint: UI.voiceAccent)).labelsHidden()
            ActionIconButton(id: "preview.copy", symbol: "doc.on.doc", label: "Copy") {}
            ActionIconButton(id: "preview.pin", symbol: "pin.fill", label: "Pin", isActive: true) {}
            ActionIconButton(id: "preview.load", symbol: "arrow.clockwise", label: "Refresh", isLoading: true) {}
            InlineConfirmDeleteButton(id: "preview.delete") {}
            InfoBadge(text: "Shown on hover.")
        }
        HStack(spacing: 12) {
            Keycap("⌥"); Keycap("V")
            BadgePill("Beta", isAccent: true); BadgePill("Local")
            ModuleSquircleBadge(symbol: "pencil", color: UI.writingAccent)
            ModuleSquircleBadge(symbol: "mic.fill", color: UI.voiceAccent, isActive: false)
            GoogleGMark(size: 20)
            LokiMark()
        }
        ChoicePills(AppAppearance.allCases, title: { $0.rawValue.capitalized },
                    isSelected: { $0 == choice }, select: { choice = $0 })
        TickRulerBar(progress: 0.4, leftLabel: "0", midLabel: "30 min", rightLabel: "1 h")
        SegmentedMeterBar(progress: 0.65, activeColor: UI.lokiGreen)
        LoadingRow("Scanning")
    }
    .padding(32)
    .frame(width: 620)
    .background(UI.detailBackground)
}

#Preview("Page scaffold") {
    @Previewable @State var isOn = true
    VStack(alignment: .leading, spacing: UI.sectionSpacing) {
        PageHeader(title: "Writing", subtitle: "Rewrite text where you type", symbol: "pencil",
                   tint: UI.writingAccent) {
            ModuleSwitch("Writing", isOn: $isOn)
        }
        SectionCard(title: "Preferences", symbol: "slider.horizontal.3", footer: "Changes apply right away.") {
            IconRow(icon: "sparkles", label: "Suggestions", info: "Offer a rewrite as you type.") {
                Toggle("Suggestions", isOn: $isOn).toggleStyle(LokiSwitchToggleStyle()).labelsHidden()
            }
            IconRow(icon: "globe", label: "Language") {
                LokiDropdownPill("Auto") { Button("English") {} }
            }
        }
        ModuleSection("History", symbol: "clock") {
            Text("Applied rewrites appear here.").foregroundStyle(UI.textSecondary)
        }
    }
    .padding(32)
    .frame(width: 620)
    .environment(\.pageTint, UI.writingAccent)
    .background(UI.detailBackground)
}
#endif
