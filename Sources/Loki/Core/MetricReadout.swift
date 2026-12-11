import SwiftUI

/// A compact, aligned label/value readout used by telemetry and detail panes.
struct MetricReadout: View {
    let label: String
    let value: String
    var labelFont: Font = UI.secondaryFont
    var valueFont: Font = UI.monoFont
    var valueColor: Color = UI.textPrimary
    var minimumGap: CGFloat = 8
    var verticalPadding: CGFloat = 0

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(labelFont)
                .foregroundStyle(UI.textSecondary)
            Spacer(minLength: minimumGap)
            Text(value)
                .font(valueFont)
                .foregroundStyle(valueColor)
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, verticalPadding)
        .accessibilityElement(children: .combine)
    }
}
