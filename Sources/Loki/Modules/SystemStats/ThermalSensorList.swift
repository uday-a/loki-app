import SwiftUI

struct ThermalSensorList: View {
    let readings: [ThermalSensorReading]
    @State private var expanded: Set<ThermalSensorReading.Part> = []

    var body: some View {
        let groups = Dictionary(grouping: readings, by: \.part)
        VStack(alignment: .leading, spacing: 4) {
            ForEach(ThermalSensorReading.Part.allCases, id: \.self) { part in
                if let sensors = groups[part] {
                    let peak = sensors.lazy.filter { !$0.isCalibrationReference }.map(\.celsius).max()
                    DisclosureGroup(isExpanded: Binding(
                        get: { expanded.contains(part) },
                        set: { if $0 { expanded.insert(part) } else { expanded.remove(part) } }
                    )) {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(Array(sensors.enumerated()), id: \.element.id) { index, sensor in
                                HStack {
                                    Text(sensor.displayName(position: index + 1))
                                    Spacer(minLength: 6)
                                    temperature(sensor.celsius)
                                }
                                .frame(minHeight: 20)
                                .help("Hardware ID · \(sensor.id)")
                                .accessibilityElement(children: .combine)
                                .accessibilityHint("Hardware ID \(sensor.id)")
                            }
                        }
                        .font(.callout)
                        .padding(.vertical, UI.spaceXS)
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: part.symbol).frame(width: 18)
                                .foregroundStyle((peak ?? 0) >= 85 ? UI.stateError : (peak ?? 0) >= 68 ? UI.caffeinateAccent : UI.statsAccent)
                                .accessibilityHidden(true)
                            Text(part.rawValue)
                            Spacer(minLength: 6)
                            if let peak {
                                temperature(peak)
                            } else {
                                Text("No live reading").foregroundStyle(UI.textSecondary)
                            }
                        }
                        .font(.callout.weight(.medium))
                        .frame(minHeight: 26)
                    }
                    .disclosureGroupStyle(FullWidthDisclosureStyle(
                        tooltip: "Warmest reading · show or hide individual sensors"
                    ))
                }
            }
        }
    }

    private func temperature(_ celsius: Double) -> some View {
        Text(String(format: "%.1f °C", celsius))
            .monospacedDigit().fixedSize()
            .accessibilityLabel("\(String(format: "%.1f", celsius)) degrees Celsius")
    }
}
