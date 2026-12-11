import SwiftUI

extension ThermalLevel {
    var explanation: String {
        switch self {
        case .cool: "Running at full speed with nothing held back."
        case .warm: "Warmer than usual. Fans may speed up, and the Mac still runs at full speed."
        case .hot: "Running hot. macOS may slow the processor and pause background work to cool down."
        case .throttling: "Too hot. macOS is slowing the processor sharply until the Mac cools down."
        }
    }

    var performanceNote: String {
        switch self {
        case .cool, .warm: "Full speed"
        case .hot: "May be slowed for heat"
        case .throttling: "Slowed for heat"
        }
    }

    var tint: Color {
        switch self {
        case .cool: UI.lokiGreen
        case .warm: UI.caffeinateAccent
        case .hot, .throttling: UI.stateError
        }
    }
}

/// The four thermal states as a stepped scale, with the current one lit and explained.
/// Hover a step to read what that state means.
struct ThermalStateScale: View {
    let thermal: ThermalTelemetry

    var body: some View {
        let level = thermal.level
        let steps = ThermalLevel.allCases
        let reached = steps.firstIndex(of: level) ?? 0
        VStack(alignment: .leading, spacing: UI.spaceSM) {
            HStack(alignment: .firstTextBaseline) {
                Text(level.title).font(UI.figureWordFont).foregroundStyle(level.tint)
                Spacer(minLength: UI.spaceSM)
                Label(performance, systemImage: "speedometer")
                    .font(UI.secondaryFont.monospacedDigit()).foregroundStyle(UI.textSecondary)
            }
            HStack(alignment: .top, spacing: 4) {
                ForEach(Array(steps.enumerated()), id: \.element) { index, step in
                    VStack(alignment: .leading, spacing: 4) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(index <= reached ? level.tint : UI.insetFill)
                            .frame(height: 8)
                        Text(step.title).font(UI.captionFont)
                            .foregroundStyle(step == level ? UI.textPrimary : UI.textMuted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .actionTooltip("\(step.title) · \(step.explanation)")
                }
            }
            .accessibilityHidden(true)
            Text(level.explanation)
                .font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Thermal state")
        .accessibilityValue("\(level.title). \(level.explanation) \(performance).")
    }

    private var performance: String {
        if let limit = thermal.cpuSpeedLimitPercent, limit < 100 { return "Processor limited to \(limit)%" }
        return thermal.level.performanceNote
    }
}
