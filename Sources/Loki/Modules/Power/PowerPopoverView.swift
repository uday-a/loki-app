import Charts
import SwiftUI

/// The same battery silhouette at both menu sizes. A partial cell keeps the fill proportional.
private struct BatteryMeter: View {
    let percent: Int
    let tint: Color

    var body: some View {
        HStack(spacing: 2) {
            Canvas { context, size in
                let count = 12, gap: CGFloat = 2
                let pitch = (size.width + gap) / CGFloat(count)
                var cells = Path()
                for index in 0..<count {
                    let rect = CGRect(x: CGFloat(index) * pitch, y: 0, width: pitch - gap, height: size.height)
                    cells.addRoundedRect(in: rect, cornerSize: CGSize(width: 2, height: 2))
                }
                context.fill(cells, with: .color(tint.opacity(0.12)))
                let width = size.width * CGFloat(min(100, max(0, percent))) / 100
                context.clip(to: Path(CGRect(x: 0, y: 0, width: width, height: size.height)))
                context.fill(cells, with: .color(tint))
            }
            .padding(4)
            .background(RoundedRectangle(cornerRadius: 7).fill(Pop.pane))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(tint.opacity(0.38)))
            Capsule().fill(tint.opacity(0.45)).frame(width: 3).padding(.vertical, 8)
        }
        .accessibilityHidden(true)
    }
}

private func estimate(for battery: PowerBatteryDetails) -> String? {
    guard battery.isCharging || battery.onBatteryPower == true else { return nil }
    guard let time = battery.formattedTimeEstimate else { return "Time estimate unavailable" }
    return battery.isCharging ? "About \(time) to full" : "About \(time) left"
}

private func wattage(_ value: Double) -> String { String(format: "%.1f W", value) }

private func chargeTint(_ battery: PowerBatteryDetails) -> Color {
    if let percent = battery.chargePercent, percent <= 15, !battery.isCharging { return Pop.attn }
    return Pop.selectionInk
}

struct PopoverBatteryGauge: View {
    let battery: PowerBatteryDetails?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label("Battery", systemImage: "battery.75percent").font(UI.cardTitleFont)
                Spacer()
                Image(systemName: "arrow.up.right").font(UI.captionFont)
                    .foregroundStyle(UI.textMuted).accessibilityHidden(true)
            }
            if let battery, battery.hasBattery {
                HStack(spacing: 10) {
                    if let percent = battery.chargePercent {
                        Text("\(percent)%").font(UI.statFont.monospacedDigit())
                            .contentTransition(.numericText())
                            .animation(reduceMotion ? nil : UI.Motion.quick, value: percent)
                        BatteryMeter(percent: percent, tint: chargeTint(battery)).frame(width: 62, height: 24)
                    } else {
                        Text("Charge unavailable").font(.headline)
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(battery.chargeStatusTitle).font(.system(size: 12, weight: .semibold))
                        if let time = estimate(for: battery) {
                            Text(time).font(.system(size: 11)).foregroundStyle(Pop.dim)
                        }
                    }
                    .multilineTextAlignment(.trailing)
                }
                .frame(maxHeight: .infinity)
            } else {
                Group {
                    if battery == nil {
                        // Same font as the figure it stands in for, so nothing jumps when it arrives.
                        Text("100%").font(UI.statFont.monospacedDigit())
                            .redacted(reason: .placeholder)
                            .accessibilityLabel("Reading battery…")
                    } else {
                        Text("No internal battery").font(.headline)
                    }
                }
                .frame(maxHeight: .infinity)
            }
            if let battery {
                Divider()
                HStack(spacing: 6) {
                    if let draw = battery.systemLoadWatts {
                        wattReading("System draw", draw)
                        Spacer(minLength: 0)
                    }
                    if battery.hasBattery, let flow = battery.batteryPowerWatts {
                        wattReading(battery.flowLabel, abs(flow))
                    } else if battery.hasBattery && battery.systemLoadWatts == nil {
                        Text("Wattage unavailable").foregroundStyle(Pop.dim)
                    }
                }
                .font(UI.captionFont.monospacedDigit())
            }
        }
        .padding(.horizontal, UI.compactCardHorizontalInset).padding(.vertical, 11)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Pop.tileRadius, style: .continuous).fill(Pop.tile))
        .accessibilityElement(children: .combine)
    }

    private func wattReading(_ title: String, _ watts: Double) -> some View {
        HStack(spacing: 4) {
            Text(title).foregroundStyle(Pop.dim)
            Text(wattage(watts)).fontWeight(.semibold)
        }
    }
}

struct PowerPopoverView: View {
    let battery: PowerBatteryDetails?
    let sensorTemperature: Double?
    let drawHistory: [Double]

    var body: some View {
        if let battery {
            if battery.hasBattery || battery.isPluggedIn || battery.systemLoadWatts != nil || !drawHistory.isEmpty {
                readings(for: battery)
            } else {
                ContentUnavailableView("No internal battery", systemImage: "desktopcomputer",
                                       description: Text("This Mac doesn’t report system power readings."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            LoadingRow("Reading power…").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func readings(for battery: PowerBatteryDetails) -> some View {
        VStack(spacing: 14) {
            HStack(alignment: .top, spacing: 20) {
                chargePanel(battery).frame(width: 205)
                VStack(alignment: .leading, spacing: 11) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        metricLabel("System draw", "waveform.path.ecg", Pop.stats)
                        Spacer()
                        if let draw = battery.systemLoadWatts {
                            Text(wattage(draw)).font(.system(size: 23, weight: .semibold).monospacedDigit())
                        } else {
                            Text("Unavailable")
                                .font(.system(size: 13, weight: .medium).monospacedDigit())
                                .foregroundStyle(Pop.dim)
                        }
                    }
                    PowerDrawPlot(samples: drawHistory)
                    Divider()
                    adapter(battery)
                }
                .padding(.vertical, 9)
                .padding(.trailing, 4)
            }
            if battery.hasBattery {
                HStack(alignment: .top, spacing: 0) {
                    vital("Battery health", "heart.fill", Pop.voice, battery.healthPercent.map { "\($0)%" },
                          battery.maxCapacityMah.map { "\($0.formatted()) mAh capacity" } ?? "Estimated capacity")
                    Divider()
                    vital("Charge cycles", "arrow.triangle.2.circlepath", Pop.dim, battery.cycleCount?.formatted(),
                          battery.ratedCycles.map { "\($0.formatted()) rated cycles" })
                    Divider()
                    vital("Battery temperature", "thermometer.medium", Pop.attn,
                          (battery.temperatureCelsius ?? sensorTemperature).map { String(format: "%.1f °C", $0) }, nil)
                }
                .padding(.vertical, 12)
                .frame(height: 90)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Pop.tile))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func chargePanel(_ battery: PowerBatteryDetails) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if battery.hasBattery {
                let symbol = battery.isCharging ? "bolt.fill" : battery.isPluggedIn ? "powerplug.fill" : "laptopcomputer"
                metricLabel(battery.chargeStatusTitle, symbol, chargeTint(battery))
                Spacer(minLength: 7)
                if let percent = battery.chargePercent {
                    BatteryMeter(percent: percent, tint: chargeTint(battery)).frame(width: 132, height: 41)
                    HStack(alignment: .firstTextBaseline, spacing: 1) {
                        Text(percent.formatted()).font(.system(size: 52, weight: .semibold).monospacedDigit())
                        Text("%").font(.system(size: 25, weight: .medium)).foregroundStyle(Pop.dim)
                    }
                    .accessibilityElement(children: .ignore).accessibilityLabel("\(percent) percent")
                } else {
                    Text("Charge unavailable").font(.headline).padding(.vertical, 6)
                }
                if let time = estimate(for: battery) {
                    Text(time).font(.system(size: 12)).foregroundStyle(Pop.dim)
                }
                Spacer(minLength: 8)
                Divider().padding(.bottom, 9)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(battery.flowLabel).font(.system(size: 12)).foregroundStyle(Pop.dim)
                    Spacer(minLength: 0)
                    Text(battery.batteryPowerWatts.map { wattage(abs($0)) } ?? "Unavailable")
                        .font(.system(size: battery.batteryPowerWatts == nil ? 13 : 18, weight: .semibold).monospacedDigit())
                }
            } else {
                Image(systemName: "powerplug").font(.system(size: 32)).foregroundStyle(Pop.dim)
                Text("No internal battery").font(.headline).padding(.top, 10)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Pop.tile))
        .accessibilityElement(children: .combine)
    }

    private func adapter(_ battery: PowerBatteryDetails) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "powerplug.fill").foregroundStyle(Pop.stats).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Power adapter").font(.system(size: 13, weight: .semibold))
                if battery.isPluggedIn, let rating = battery.adapterWatts {
                    Text("\(rating) W rated").font(.system(size: 11)).foregroundStyle(Pop.dim)
                }
            }
            Spacer()
            Text(adapterReading(battery)).font(.system(size: 14, weight: .medium).monospacedDigit())
        }
        .frame(minHeight: 36)
        .accessibilityElement(children: .combine)
    }

    private func adapterReading(_ battery: PowerBatteryDetails) -> String {
        if battery.isPluggedIn { return battery.adapterInputWatts.map(wattage) ?? "Connected" }
        return battery.hasBattery ? "Disconnected" : "Unavailable"
    }

    private func metricLabel(_ title: String, _ symbol: String, _ tint: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(tint).accessibilityHidden(true)
            Text(title)
        }
        .font(.system(size: 13, weight: .semibold))
    }

    private func vital(_ label: String, _ symbol: String, _ tint: Color, _ value: String?, _ detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            metricLabel(label, symbol, tint)
            Text(value ?? "Unavailable")
                .font(.system(size: value == nil ? 15 : 24, weight: .semibold).monospacedDigit())
                .foregroundStyle(value == nil ? Pop.dim : Pop.ink)
            if let detail { Text(detail).font(.system(size: 11)).foregroundStyle(Pop.dim) }
        }
        .padding(.horizontal, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct PowerDrawPlot: View {
    let samples: [Double]

    var body: some View {
        if let peak = samples.max(), let low = samples.min() {
            chart(peak: peak, low: low)
        } else {
            Text("No system draw samples yet").font(.callout).foregroundStyle(Pop.dim)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func chart(peak: Double, low: Double) -> some View {
        let ceiling = max(25, ceil(peak / 25) * 25)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .top, spacing: 7) {
                VStack(alignment: .trailing) {
                    Text("\(Int(ceiling)) W")
                    Spacer()
                    Text("0")
                }
                .font(.system(size: 10).monospacedDigit()).foregroundStyle(Pop.dim)
                Chart {
                    ForEach([0.0, ceiling / 2, ceiling], id: \.self) { level in
                        RuleMark(y: .value("Watts", level))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 4])).foregroundStyle(Pop.line)
                    }
                    ForEach(samples.indices, id: \.self) { index in
                        let x = samples.count == 1 ? 1 : index
                        AreaMark(x: .value("Sample", x), y: .value("Draw", samples[index]))
                            .foregroundStyle(Pop.stats.opacity(0.12))
                        LineMark(x: .value("Sample", x), y: .value("Draw", samples[index]))
                            .lineStyle(StrokeStyle(lineWidth: 2, lineJoin: .round)).foregroundStyle(Pop.stats)
                        if index == samples.indices.last {
                            PointMark(x: .value("Sample", x), y: .value("Draw", samples[index]))
                                .symbolSize(24).foregroundStyle(Pop.stats)
                        }
                    }
                }
                .chartXAxis(.hidden).chartYAxis(.hidden)
                .chartXScale(domain: 0...max(1, samples.count - 1), range: .plotDimension(padding: 3))
                .chartYScale(domain: 0...ceiling, range: .plotDimension(padding: 3))
            }
            HStack {
                Text("Recent peak · \(wattage(peak))")
                Spacer()
                Text("Now")
            }
            .font(.system(size: 10)).foregroundStyle(Pop.dim)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("System draw history")
        .accessibilityValue("\(samples.count) readings, \(wattage(low)) to \(wattage(peak))")
    }
}
