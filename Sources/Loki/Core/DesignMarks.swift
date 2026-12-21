import AppKit
import SwiftUI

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
        .padding(.horizontal, UI.spaceMD)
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
