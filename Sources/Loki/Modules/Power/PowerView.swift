import SwiftUI

struct PowerView: View {
    @State private var battery: PowerBatteryDetails?
    @State private var health: PowerHealthReport?
    @State private var lowPowerMode = false
    @State private var thermal: ThermalTelemetry?
    private let window = MainWindowModel.shared

    var body: some View {
        DetailPageScaffold(title: MainSection.power.title, subtitle: "Charging, battery health, and power use.",
                           tint: UI.lokiGreen, isFullWidth: true) {
            if let battery, battery.hasBattery {
                PowerReadings(battery: battery, health: health, lowPowerMode: lowPowerMode, thermal: thermal)
            } else if battery != nil {
                ContentUnavailableView("No internal battery reported", systemImage: "powerplug",
                                       description: Text("Battery readings appear here on a Mac with a built-in battery."))
            } else {
                LoadingRow("Reading battery…").frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .task(id: window.isWindowVisible) {
            guard window.isWindowVisible else { return }
            while !Task.isCancelled {
                // One sensor scan feeds both the heat readout and the battery temperature.
                let (sample, heat) = await Task.detached(priority: .utility) {
                    let heat = HardwareTelemetryProvider.readThermalTelemetry()
                    var sample = HardwareTelemetryProvider.readPowerBatteryDetails()
                    if sample.hasBattery, sample.temperatureCelsius == nil { sample.temperatureCelsius = heat.batterySensorCelsius }
                    return (sample, heat)
                }.value
                guard !Task.isCancelled else { return }
                battery = sample
                thermal = heat
                lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
                if sample.hasBattery, health == nil {
                    let report = await Task.detached(priority: .utility) { PowerHealthReport.read() }.value
                    guard !Task.isCancelled else { return }
                    health = report
                }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

}

// The visible page owns sampling. The readout only presents the latest values.
struct PowerReadings: View {
    let battery: PowerBatteryDetails
    let health: PowerHealthReport?
    let lowPowerMode: Bool
    var thermal: ThermalTelemetry?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: UI.sectionSpacing) {
            chargeOverview

            OverviewColumns {
                ModuleSection("Battery capacity", symbol: "battery.75percent") { capacityDetails }
            } secondary: {
                ModuleSection("Charge cycles", symbol: "arrow.triangle.2.circlepath") { cycleDetails }
            }
            ModuleSection("Power and temperature", symbol: "waveform.path.ecg") {
                AdaptiveCardGrid(minimumColumnWidth: 150, maximumColumns: 3, spacing: UI.spaceMD) {
                    headline(battery.systemLoadWatts.map { String(format: "%.1f W", $0) }, caption: "System draw")
                    headline(battery.temperatureCelsius.map { String(format: "%.1f °C", $0) }, caption: "Battery temperature")
                    if battery.isPluggedIn {
                        headline(battery.adapterWatts.map { "\($0) W" } ?? "Connected", caption: "Power adapter")
                    } else {
                        headline(battery.onBatteryPower == true ? "Unplugged" : nil, caption: "Power adapter")
                    }
                }
            }
            if let thermal {
                ModuleSection("Heat", symbol: "thermometer.medium") {
                    OverviewColumns {
                        ThermalStateScale(thermal: thermal)
                    } secondary: {
                        AdaptiveCardGrid(minimumColumnWidth: 150, maximumColumns: 2, spacing: UI.spaceMD) {
                            let hottest = thermal.hottestSensor
                            headline(hottest.map { String(format: "%.1f °C", $0.celsius) },
                                     caption: hottest.map { "Hottest sensor · \($0.part.rawValue)" } ?? "Hottest sensor")
                            headline(thermal.fastestFanRPM.map { $0 == 0 ? "Stopped" : "\($0.formatted()) RPM" },
                                     caption: thermal.fans.count > 1 ? "Fastest of \(thermal.fans.count) fans" : "Fan speed")
                        }
                    }
                }
            }
            ModuleDisclosure("Electrical details", symbol: "bolt", summary: lowPowerMode ? "Low Power Mode on" : "Low Power Mode off") {
                OverviewColumns {
                    supplyReadings
                } secondary: {
                    packReadings
                }
            }
        }
    }

    private var chargeOverview: some View {
        VStack(alignment: .leading, spacing: UI.spaceLG) {
            HStack(alignment: .top, spacing: UI.spaceLG) {
                VStack(alignment: .leading, spacing: 3) {
                    Label(battery.chargeStatusTitle, systemImage: battery.isCharging ? "bolt.fill" : "laptopcomputer")
                        .font(UI.cardTitleFont)
                    Text(battery.chargePercent.map { "\($0)%" } ?? "Unavailable")
                        .font(.system(size: 52, weight: .semibold).monospacedDigit())   // the page's one big object
                }
                .accessibilityElement(children: .combine)
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    Text(battery.flowLabel).font(UI.cardTitleFont)
                    Text(battery.batteryPowerWatts.map { String(format: "%.1f W", abs($0)) } ?? "Unavailable")
                        .font(UI.figureWordFont.monospacedDigit())   // same face as every Power figure
                        .contentTransition(.numericText())
                        .animation(reduceMotion ? nil : UI.Motion.quick, value: battery.batteryPowerWatts)
                    if battery.isCharging || battery.onBatteryPower == true {
                        let estimate = battery.formattedTimeEstimate
                        Text(estimate.map { battery.isCharging ? "\($0) until full" : "\($0) remaining" } ?? "Time estimate unavailable")
                            .font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            if let percent = battery.chargePercent {
                GeometryReader { geometry in
                    let width = geometry.size.width
                    let fillWidth = width * CGFloat(min(100, max(0, percent))) / 100
                    let color = percent <= 15 && !battery.isCharging ? UI.caffeinateAccent : UI.lokiGreen
                    ZStack(alignment: .leading) {
                        Rectangle().fill(UI.insetFill)
                        Rectangle().fill(color).frame(width: fillWidth)
                    }
                    .mask {
                        HStack(spacing: 3) {
                            ForEach(0..<36, id: \.self) { _ in RoundedRectangle(cornerRadius: 2) }
                        }
                    }
                }
                .frame(height: 16)
                .accessibilityHidden(true)
            }
            if battery.isPluggedIn, !battery.isCharging, !battery.isFullyCharged, battery.onBatteryPower != true {
                Text("Plugged in and holding at this level. macOS does this for Optimized Battery Charging, a charge limit, or heat.")
                    .font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .moduleLead()
    }

    private var capacityDetails: some View {
        let percent = health?.maximumPercent ?? battery.healthPercent
        let scale = [battery.remainingCapacityMah, battery.maxCapacityMah, battery.designCapacityMah].compactMap { $0 }.max()
        return VStack(alignment: .leading, spacing: UI.spaceSM) {
            headline(percent.map { "\($0)%" }, caption: health?.maximumPercent == nil ? "Estimated maximum capacity" : "Maximum capacity")
            capacityReading("Charge now", value: battery.remainingCapacityMah, scale: scale, tint: UI.lokiGreen)
            capacityReading("Full capacity", value: battery.maxCapacityMah, scale: scale, tint: UI.statsAccent)
            reading("Design capacity", capacity(battery.designCapacityMah))
            if let design = battery.designCapacityMah, let full = battery.maxCapacityMah, design > full {
                reading("Lost to wear", capacity(design - full))
            }
            reading("Condition", battery.condition ?? health?.condition)
        }
    }

    private func capacityReading(_ label: String, value: Int?, scale: Int?, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            reading(label, capacity(value))
            if let value, let scale, scale > 0 {
                ProgressView(value: Double(max(0, value)), total: Double(scale))
                    .progressViewStyle(.linear).tint(tint).accessibilityHidden(true)
            }
        }
    }

    private var cycleDetails: some View {
        VStack(alignment: .leading, spacing: UI.spaceSM) {
            headline(battery.cycleCount?.formatted(),
                     caption: battery.ratedCycles.map { "of \($0.formatted()) rated" } ?? "Cycles used")
            if let used = battery.cycleCount, let rated = battery.ratedCycles, rated > 0 {
                TickRulerBar(progress: Double(min(max(0, used), rated)) / Double(rated),
                             leftLabel: "0", midLabel: "", rightLabel: rated.formatted())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Rated cycle count")
                    .accessibilityValue("\(used) of \(rated)")
            }
            Text("One cycle is a full battery’s worth of use, even across several charges. A battery can keep working past its rated count.")
                .font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var packReadings: some View {
        VStack(alignment: .leading, spacing: UI.spaceSM) {
            groupTitle("Battery readings")
            reading("Voltage", battery.batteryVoltageMv.map { String(format: "%.2f V", Double($0) / 1000) })
            reading("Current", battery.batteryCurrentMa.map { String(format: "%+.2f A", Double($0) / 1000) })
            if let charge = battery.remainingCapacityMah, let voltage = battery.batteryVoltageMv {
                reading("Energy stored", String(format: "About %.0f Wh", Double(charge) * Double(voltage) / 1_000_000))
            }
        }
    }

    private var supplyReadings: some View {
        VStack(alignment: .leading, spacing: UI.spaceSM) {
            groupTitle("Mac and adapter")
            if battery.isPluggedIn {
                if let name = battery.adapterName { reading("Adapter", name) }
                reading("Adapter rating", battery.adapterWatts.map { "\($0) W" })
                reading("Power from adapter", battery.adapterInputWatts.map { String(format: "%.1f W", $0) })
                if let voltage = battery.adapterVoltageMv { reading("Adapter voltage", String(format: "%.1f V", Double(voltage) / 1000)) }
                if let current = battery.adapterAmperageMa { reading("Adapter rated current", String(format: "%.2f A", Double(current) / 1000)) }
            }
            reading("Low Power Mode", lowPowerMode ? "On" : "Off")
        }
    }

    private func groupTitle(_ title: String) -> some View {
        Text(title).font(UI.cardTitleFont).foregroundStyle(UI.textPrimary)
            .padding(.bottom, UI.spaceXS)
            .accessibilityAddTraits(.isHeader)
    }

    private func capacity(_ value: Int?) -> String? {
        value.map { "\($0.formatted()) mAh" }
    }

    private func headline(_ value: String?, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value ?? "Unavailable")
                .font(UI.figureWordFont.monospacedDigit())   // one proportional face, tabular digits
                .foregroundStyle(value == nil ? UI.textSecondary : UI.textPrimary)
            Text(caption).font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func reading(_ label: String, _ value: String?) -> some View {
        MetricReadout(
            label: label,
            value: value ?? "Unavailable",
            valueFont: UI.secondaryFont.monospacedDigit(),   // "Good" and "Unavailable" are words, not figures
            valueColor: value == nil ? UI.textSecondary : UI.textPrimary
        )
    }
}

extension PowerBatteryDetails {
    var flowLabel: String {
        guard let watts = batteryPowerWatts, watts != 0 else { return "Battery power" }
        return watts > 0 ? "Charge rate" : "Discharge rate"
    }

    var chargeStatusTitle: String {
        if isCharging { return "Charging" }
        if onBatteryPower == true { return isPluggedIn ? "On battery · adapter connected" : "On battery" }
        if isFullyCharged { return "Fully charged" }
        if isPluggedIn { return "Plugged in · not charging" }
        return "Battery"
    }

    var formattedTimeEstimate: String? {
        timeRemainingMinutes.flatMap { $0 > 0 ? SystemStatsFormatting.formatMinutes($0) : nil }
    }
}
