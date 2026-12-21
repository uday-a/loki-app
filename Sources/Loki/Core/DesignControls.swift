import AppKit
import SwiftUI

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
        .padding(.horizontal, UI.spaceMD)
        .padding(.vertical, 5.5)
        // A key. Opaque so its ledge doesn't show through; pressing sets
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
            .padding(.horizontal, UI.spaceSM)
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
