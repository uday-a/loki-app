import AppKit
import SwiftUI

// MARK: - Header Telemetry Pills

struct SystemStatsHeaderPills: View {
    let selfCost: LokiSelfCostSnapshot?
    let thermal: ThermalTelemetry?
    let powerDetails: PowerBatteryDetails?
    let battery: BatterySnapshot
    let hasBattery: Bool

    var body: some View {
        HStack(spacing: 8) {
            HeaderStatusPill(
                icon: "sparkles.rectangle.stack",
                tint: UI.statsAccent,
                text: SystemStatsFormatting.selfFootprintPill(selfCost),
                tooltip: selfCostTooltip
            )

            HeaderStatusPill(
                icon: thermalIcon,
                tint: thermalTint,
                text: SystemStatsFormatting.thermalPill(thermal),
                tooltip: thermalTooltip
            )

            if let batteryText = SystemStatsFormatting.batteryPill(
                details: powerDetails,
                fallback: battery,
                hasBattery: hasBattery
            ) {
                HeaderStatusPill(
                    icon: batteryIcon,
                    tint: batteryTint,
                    text: batteryText,
                    tooltip: batteryTooltip
                )
            }
        }
    }

    private var selfCostTooltip: String {
        guard let selfCost else { return "Loki memory and CPU footprint" }
        var base = "Loki uses \(SystemStatsFormatting.formatBytes(selfCost.lokiFootprintBytes)) RAM and \(String(format: "%.1f%%", selfCost.lokiCPUPercent)) CPU"
        if let mlxBytes = selfCost.mlxFootprintBytes {
            base += " · Local model uses \(SystemStatsFormatting.formatBytes(mlxBytes))"
        }
        return base
    }

    private var thermalIcon: String {
        switch thermal?.level ?? .cool {
        case .cool: return "thermometer.low"
        case .warm: return "thermometer.medium"
        case .hot, .throttling: return "thermometer.high"
        }
    }

    private var thermalTint: Color {
        switch thermal?.level ?? .cool {
        case .cool: return UI.lokiGreen
        case .warm: return UI.caffeinateAccent
        case .hot, .throttling: return UI.stateError
        }
    }

    private var thermalTooltip: String {
        guard let thermal else { return "Mac thermal state" }
        var parts = ["Thermal state: \(thermal.level.title)"]
        if let temp = thermal.socTemperatureCelsius {
            parts.append(String(format: "Chip %.1f °C", temp))
        }
        if let rpm = thermal.primaryFanRPM {
            parts.append("Fan \(rpm) RPM")
        }
        return parts.joined(separator: " · ")
    }

    private var batteryIcon: String {
        if !hasBattery { return "powerplug.fill" }
        return battery.isCharging || powerDetails?.isCharging == true ? "battery.100.bolt" : "battery.100"
    }

    private var batteryTint: Color {
        if battery.isCharging || powerDetails?.isCharging == true { return UI.lokiGreen }
        if hasBattery && battery.percent <= 20 { return UI.caffeinateAccent }
        return UI.textSecondary
    }

    private var batteryTooltip: String {
        if !hasBattery { return "Connected to AC power" }
        var parts = ["Battery \(battery.percent)%"]
        if let health = powerDetails?.healthPercent { parts.append("\(health)% maximum capacity") }
        if let cycles = powerDetails?.cycleCount { parts.append("\(cycles) cycles") }
        if let watts = powerDetails?.adapterWatts, powerDetails?.isPluggedIn == true {
            parts.append("\(watts) W charger")
        }
        return parts.joined(separator: " · ")
    }
}

private struct HeaderStatusPill: View {
    let icon: String
    let tint: Color
    let text: String
    let tooltip: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(tint)
            Text(text)
                .font(UI.captionFont.monospacedDigit())
                .foregroundStyle(UI.textSecondary)
                .lineLimit(1)
        }
        .padding(.horizontal, UI.spaceSM)
        .padding(.vertical, UI.spaceXS)
        .background(Capsule(style: .continuous).fill(UI.surfaceInset))
        .overlay(Capsule(style: .continuous).strokeBorder(UI.controlBorder, lineWidth: 1))
        .actionTooltip(tooltip)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tooltip)
    }
}

// MARK: - Overview Hardware & Ports Summary Strip

struct OverviewHardwarePortsSummaryCard: View {
    let thermal: ThermalTelemetry?
    let power: PowerBatteryDetails?
    let battery: BatterySnapshot
    let hasBattery: Bool
    let hasScannedPorts: Bool
    let hasScannedOrphans: Bool
    let ports: [ListeningPortInfo]
    let orphans: [DevProcessInfo]
    let onSelectTab: (SystemStatsPageTab) -> Void

    var body: some View {
        let lanCount = ports.filter(\.isExposedToLAN).count
        let orphanBytes = orphans.reduce(UInt64(0)) { $0 + $1.physFootprintBytes }

        return ModuleSection("Hardware and ports", symbol: "cpu") {
            AdaptiveCardGrid(minimumColumnWidth: 220, maximumColumns: 4, spacing: UI.spaceMD) {
                summaryTile(
                    icon: "thermometer.medium",
                    tint: thermalTint,
                    title: "Thermals",
                    value: SystemStatsFormatting.thermalPill(thermal),
                    detail: thermalSubline,
                    actionTitle: "Sensors",
                    tooltip: "Open Thermals and power tab"
                ) {
                    onSelectTab(.thermalsPower)
                }

                summaryTile(
                    icon: "fanblades",
                    tint: UI.statsAccent,
                    title: "Cooling and power",
                    value: fanOrPowerValue,
                    detail: powerSubline,
                    actionTitle: "Details",
                    tooltip: "Open Thermals and power tab"
                ) {
                    onSelectTab(.thermalsPower)
                }

                summaryTile(
                    icon: "network",
                    tint: lanCount > 0 ? UI.caffeinateAccent : UI.statsAccent,
                    title: "Listening ports",
                    value: "\(String(ports.count)) active",
                    valueLoading: !hasScannedPorts,
                    detail: hasScannedPorts
                        ? (lanCount > 0 ? "\(String(lanCount)) exposed on network" : (ports.isEmpty ? "No listening ports" : "Localhost only"))
                        : "Reading listening ports…",
                    actionTitle: "Inspect",
                    tooltip: "Open Listening ports tab"
                ) {
                    onSelectTab(.ports)
                }

                summaryTile(
                    icon: "terminal",
                    tint: hasScannedOrphans ? (orphans.isEmpty ? UI.lokiGreen : UI.caffeinateAccent) : UI.textSecondary,
                    title: "Orphaned processes",
                    value: orphans.isEmpty ? "Clean" : "\(String(orphans.count)) running",
                    valueLoading: !hasScannedOrphans,
                    detail: hasScannedOrphans
                        ? (orphans.isEmpty
                            ? "No orphaned dev processes"
                            : "\(SystemStatsFormatting.formatBytes(orphanBytes)) RAM reclaimable")
                        : "Reading developer processes…",
                    actionTitle: "Review",
                    tooltip: "Open Apps and orphans tab"
                ) {
                    onSelectTab(.appsAndOrphans)
                }
            }
        }
    }

    private var thermalTint: Color {
        switch thermal?.level ?? .cool {
        case .cool: return UI.lokiGreen
        case .warm: return UI.caffeinateAccent
        case .hot, .throttling: return UI.stateError
        }
    }

    private var thermalSubline: String {
        var parts: [String] = []
        if let ssd = thermal?.storageTemperatureCelsius {
            parts.append("SSD \(Int(ssd.rounded())) °C")
        }
        if let bat = thermal?.batterySensorCelsius {
            parts.append("Battery \(Int(bat.rounded())) °C")
        }
        if parts.isEmpty, let count = thermal?.sensors.count, count > 0 {
            parts.append("\(String(count)) hardware sensors")
        }
        return parts.isEmpty ? "System thermal sensors" : parts.joined(separator: " · ")
    }

    private var fanOrPowerValue: String {
        if let rpm = thermal?.primaryFanRPM {
            return "\(String(rpm)) RPM"
        }
        if let watts = power?.systemLoadWatts {
            return String(format: "%.1f W", watts)
        }
        if let watts = power?.adapterInputWatts {
            return String(format: "%.1f W", watts)
        }
        if let watts = power?.adapterWatts, power?.isPluggedIn == true {
            return "\(String(watts)) W rated"
        }
        return thermal == nil && power == nil ? "Reading power…" : "Unavailable"
    }

    private var powerSubline: String {
        var parts: [String] = []
        if thermal?.primaryFanRPM != nil {
            parts.append("Fan speed")
        }
        if let watts = power?.systemLoadWatts {
            parts.append(thermal?.primaryFanRPM == nil ? "System draw" : String(format: "System draw %.1f W", watts))
        } else if let watts = power?.adapterInputWatts {
            parts.append(thermal?.primaryFanRPM == nil ? "Adapter input" : String(format: "Adapter input %.1f W", watts))
        } else if let watts = power?.adapterWatts, power?.isPluggedIn == true {
            parts.append("\(String(watts)) W charger rating")
        } else if power != nil || thermal != nil {
            parts.append("Power reading unavailable")
        }
        if let health = power?.healthPercent {
            parts.append("\(String(health))% health")
        } else if hasBattery {
            parts.append("\(String(battery.percent))% battery")
        }
        return parts.isEmpty ? "Reading power and cooling…" : parts.joined(separator: " · ")
    }

    private func summaryTile(
        icon: String,
        tint: Color,
        title: String,
        value: String,
        valueLoading: Bool = false,
        detail: String,
        actionTitle: String,
        tooltip: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: icon)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(tint)
                    Text(title)
                        .font(UI.captionFont)
                        .foregroundStyle(UI.textSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    HStack(spacing: 2) {
                        Text(actionTitle)
                        Image(systemName: "arrow.up.right")
                    }
                    .font(UI.captionFont)
                    .foregroundStyle(UI.statsAccent)
                }

                Text(value)
                    .font(UI.cardTitleFont.monospacedDigit())
                    .foregroundStyle(UI.textPrimary)
                    .lineLimit(1)
                    .redacted(reason: valueLoading ? .placeholder : [])

                Text(detail)
                    .font(UI.captionFont.monospacedDigit())
                    .foregroundStyle(UI.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(UI.spaceMD)
            .frame(maxWidth: .infinity, alignment: .leading)
            .tileSurface()
        }
        .buttonStyle(ScalePressButtonStyle())
        .actionTooltip(tooltip)
    }
}

// MARK: - Thermals & Power Tab Content

struct ThermalsAndPowerTabContent: View {
    let thermal: ThermalTelemetry?
    let power: PowerBatteryDetails?
    let battery: BatterySnapshot
    let hasBattery: Bool
    let selfCost: LokiSelfCostSnapshot?
    let bluetoothDevices: [BluetoothDeviceBattery]

    var body: some View {
        VStack(alignment: .leading, spacing: UI.spaceLG) {
            SectionCard {
                OverviewColumns(primaryFraction: 0.44) {
                    chipReading
                } secondary: {
                    fanReadings
                }
            }

            if let thermal {
                ModuleSection("Thermal state", symbol: "thermometer.medium") { ThermalStateScale(thermal: thermal) }
            }

            FanControlsView(thermal: thermal)

            OverviewColumns(primaryFraction: 0.52) {
                ModuleSection("Temperature sensors", symbol: "thermometer.medium") {
                    if let sensors = thermal?.sensors, !sensors.isEmpty {
                        ThermalSensorList(readings: sensors)
                    } else if thermal == nil {
                        LoadingRow("Reading temperature sensors…")
                    } else {
                        Text("No temperature sensors reported")
                            .font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
                    }
                }
            } secondary: {
                ModuleSection("Power and resources", symbol: "bolt") {
                    powerDetails
                    accessoryBatteries
                    appResources
                }
            }
        }
    }

    private var chipReading: some View {
        VStack(alignment: .leading, spacing: UI.spaceXS) {
            Label("Hottest chip sensor", systemImage: "cpu")
                .font(UI.cardTitleFont)
                .accessibilityAddTraits(.isHeader)
            if let peak = thermal?.socTemperatureCelsius {
                Text(String(format: "%.1f °C", peak))
                    .font(UI.leadFont.monospacedDigit())
            } else if thermal == nil {
                Text("00.0 °C")
                    .font(UI.leadFont.monospacedDigit())
                    .redacted(reason: .placeholder)
                    .accessibilityLabel("Reading chip temperature")
            } else {
                Text("Unavailable")
                    .font(UI.cardTitleFont).foregroundStyle(UI.textSecondary)
            }
            if let thermal {
                let average = thermal.socAverageCelsius.map { String(format: "Average %.1f °C", $0) }
                Text([thermal.level.title, average].compactMap { $0 }.joined(separator: " · "))
                    .font(UI.secondaryFont.monospacedDigit()).foregroundStyle(UI.textSecondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var fanReadings: some View {
        VStack(alignment: .leading, spacing: UI.spaceSM) {
            HStack {
                Label("Fan speeds", systemImage: "fanblades")
                    .font(UI.cardTitleFont).accessibilityAddTraits(.isHeader)
                Spacer()
                Toggle("Show in menu bar", isOn: Binding(
                    get: { MainWindowModel.shared.showInMenuBar && MenuBarLookStore.shared.items.contains(.fanSpeed) },
                    set: { show in
                        MenuBarLookStore.shared.setItem(.fanSpeed, shown: show)
                        if show { MainWindowModel.shared.showInMenuBar = true }
                    }
                ))
                .font(UI.captionFont).toggleStyle(.switch).controlSize(.mini)
                .accessibilityLabel("Show fan speed in the menu bar")
                .actionTooltip("Show the fastest fan’s current speed in the menu bar")
            }
            if let thermal {
                if !thermal.fans.isEmpty {
                    ForEach(thermal.fans) { fan in
                        if fan.minRPM != nil || fan.maxRPM != nil || fan.targetRPM != nil {
                            DisclosureGroup {
                                VStack(spacing: UI.spaceXS) {
                                    if let rpm = fan.targetRPM { statRow("Target", "\(rpm.formatted()) RPM") }
                                    if let rpm = fan.minRPM { statRow("Minimum", "\(rpm.formatted()) RPM") }
                                    if let rpm = fan.maxRPM { statRow("Maximum", "\(rpm.formatted()) RPM") }
                                }
                                .padding(.vertical, UI.spaceXS)
                            } label: {
                                fanSpeed(fan)
                            }
                            .disclosureGroupStyle(FullWidthDisclosureStyle(
                                tooltip: "Show speed details for fan \(fan.id + 1)"
                            ))
                        } else {
                            fanSpeed(fan)
                        }
                    }
                } else if !thermal.fanRPMs.isEmpty {
                    ForEach(thermal.fanRPMs.indices, id: \.self) { index in
                        fanSpeed(FanTelemetry(id: index, currentRPM: thermal.fanRPMs[index]))
                    }
                } else {
                    Text("No fan speeds reported").font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
                }
            } else {
                LoadingRow("Reading fan speeds…")
            }
        }
    }

    private func fanSpeed(_ fan: FanTelemetry) -> some View {
        HStack(spacing: UI.spaceSM) {
            Text("Fan \(fan.id + 1)")
            Spacer(minLength: UI.spaceSM)
            if let maximum = fan.maxRPM, maximum > 0 {
                ProgressView(value: Double(min(maximum, max(0, fan.currentRPM))), total: Double(maximum))
                    .progressViewStyle(.linear).tint(UI.statsAccent)
                    .frame(maxWidth: 110)
                    .accessibilityHidden(true)
            }
            Text("\(fan.currentRPM.formatted()) RPM").monospacedDigit().fixedSize()
        }
        .font(UI.bodyMediumFont)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var powerDetails: some View {
        let charge = power?.chargePercent ?? (hasBattery ? battery.percent : nil)
        let source: String = {
            if let power, power.hasBattery { return power.chargeStatusTitle }
            if hasBattery { return battery.isCharging ? "Charging" : battery.isPluggedIn ? "Plugged in" : "On battery" }
            if power?.isPluggedIn == true { return "Power adapter" }
            return "Unavailable"
        }()
        let summary = charge.map { "\($0)% · \(source)" } ?? source
        return ModuleDisclosure("Power and battery", symbol: "powerplug", summary: summary) {
            if let time = power?.formattedTimeEstimate {
                statRow(power?.isCharging == true ? "Time to full" : "Time remaining", time)
            }
            if let watts = power?.systemLoadWatts { statRow("System draw", String(format: "%.1f W", watts)) }
            if let power, let watts = power.batteryPowerWatts { statRow(power.flowLabel, String(format: "%.1f W", abs(watts))) }
            if let watts = power?.adapterInputWatts { statRow("Adapter input", String(format: "%.1f W", watts)) }
            if let watts = power?.adapterWatts {
                let detail: String = {
                    guard let mv = power?.adapterVoltageMv, let ma = power?.adapterAmperageMa else { return "\(watts) W" }
                    return String(format: "%d W · %.1f V · %.2f A", watts, Double(mv) / 1000, Double(ma) / 1000)
                }()
                statRow("Charger rating", detail)
            }
            if let health = power?.healthPercent { statRow("Battery health", "\(health)%") }
            if let capacity = power?.maxCapacityMah, let design = power?.designCapacityMah {
                statRow("Full / design capacity", "\(capacity.formatted()) / \(design.formatted()) mAh")
            }
            if let condition = power?.condition { statRow("Condition", condition) }
            if let count = power?.cycleCount { statRow("Cycle count", count.formatted()) }
            if power == nil { Text("Power details unavailable").font(UI.secondaryFont).foregroundStyle(UI.textSecondary) }
        }
    }

    private var accessoryBatteries: some View {
        let count = bluetoothDevices.count
        return ModuleDisclosure("Accessory batteries", symbol: "wave.3.right",
                                summary: count == 1 ? "1 device" : "\(count) devices") {
            if bluetoothDevices.isEmpty {
                Text("No accessory battery readings reported").font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
            }
            ForEach(bluetoothDevices) { device in
                HStack(spacing: UI.spaceSM) {
                    Image(systemName: device.kind.symbolName).foregroundStyle(UI.statsAccent).accessibilityHidden(true)
                    Text(device.name)
                    Spacer(minLength: UI.spaceSM)
                    if device.isCharging == true {
                        Image(systemName: "bolt.fill").foregroundStyle(UI.lokiGreen).accessibilityLabel("Charging")
                    }
                    Text("\(device.percent)%").monospacedDigit()
                        .foregroundStyle(device.percent <= 15 ? UI.stateError : UI.textPrimary)
                }
                .font(UI.secondaryFont)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var appResources: some View {
        ModuleDisclosure("Loki and local model", symbol: "memorychip",
                         summary: selfCost.map { SystemStatsFormatting.formatBytes($0.lokiFootprintBytes + ($0.mlxFootprintBytes ?? 0)) } ?? "Reading memory…") {
            if let selfCost {
                statRow("Loki", "\(SystemStatsFormatting.formatBytes(selfCost.lokiFootprintBytes)) · \(String(format: "%.1f%% CPU", selfCost.lokiCPUPercent))")
                if let model = selfCost.mlxFootprintBytes {
                    let cpu = selfCost.mlxCPUPercent.map { String(format: "%.1f%% CPU", $0) }
                    statRow("Local model", [SystemStatsFormatting.formatBytes(model), cpu].compactMap { $0 }.joined(separator: " · "))
                } else {
                    statRow("Local model", selfCost.mlxServerPID == nil ? "Asleep" : "Reading model memory…")
                }
            } else {
                LoadingRow("Reading memory usage…")
            }
        }
    }

    private func statRow(_ label: String, _ value: String) -> some View {
        MetricReadout(
            label: label,
            value: value,
            valueFont: UI.secondaryFont.monospacedDigit()
        )
    }
}

// MARK: - Listening Ports Inspector Section

struct ListenerScopeSummary: View {
    let ports: [ListeningPortInfo]

    var body: some View {
        if !ports.isEmpty {
            let lan = ports.filter(\.isExposedToLAN).count
            let unspecified = ports.filter { !$0.isExposedToLAN && $0.bindAddress.isEmpty }.count
            let local = ports.count - lan - unspecified
            let segments: [SegmentedDistributionBar.Segment] = [
                .init(id: "local", value: Double(local), color: UI.statsAccent, label: "Loopback"),
                .init(id: "lan", value: Double(lan), color: UI.caffeinateAccent, label: "LAN"),
                .init(id: "unknown", value: Double(unspecified), color: UI.textSecondary, label: "Unspecified")
            ].filter { $0.value > 0 }
            ModuleSection("Listener addresses", symbol: "network") {
                SegmentedDistributionBar(segments: segments, height: 8)
                HStack {
                    ForEach(segments) { segment in
                        HStack(spacing: 4) {
                            Circle().fill(segment.color).frame(width: 7, height: 7).accessibilityHidden(true)
                            Text("\(Int(segment.value)) \(segment.label)").font(UI.secondaryFont.monospacedDigit())
                        }
                    }
                    Spacer()
                    let owners = Set(ports.map(\.pid)).count
                    Text("\(owners) \(owners == 1 ? "process" : "processes")")
                        .font(UI.captionFont).foregroundStyle(UI.textSecondary)
                }
            }
        }
    }
}

/// Second line of a dev-process row: the command, then its working folder.
struct DevProcessDetailLine: View {
    let proc: DevProcessInfo

    var body: some View {
        HStack(spacing: 8) {
            if !proc.commandHint.isEmpty {
                Text(proc.commandHint)
                    .font(UI.monoFont)
                    .foregroundStyle(UI.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(proc.commandHint)
            }

            if let dir = proc.workingDirectory, dir.path != "/" {
                RevealFolderButton(folder: dir)
            }
        }
    }
}

/// A folder's name; a click shows the folder in Finder.
struct RevealFolderButton: View {
    let folder: URL

    var body: some View {
        Button {
            NSWorkspace.shared.activateFileViewerSelecting([folder])
        } label: {
            Label(folder.lastPathComponent, systemImage: "folder")
                .font(UI.captionFont)
                .foregroundStyle(UI.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .buttonStyle(.plain)
        .actionTooltip("Reveal \(folder.path) in Finder")
    }
}

/// The listening-ports list wired to the stats service, with its own
/// force-quit confirmation. System Stats and Dev Monitor both show it.
struct ListeningPortsPanel: View {
    @Bindable var service: SystemStatsService
    @Binding var filterText: String
    @State private var portToForceQuit: ListeningPortInfo?

    var body: some View {
        ListeningPortsInspectorSection(
            ports: service.listeningPorts,
            hasScanned: service.hasScannedPorts,
            filterText: $filterText,
            onCopyURL: { info in
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(info.urlString, forType: .string)
                service.feedbackMessage = "Copied \(info.urlString) to clipboard."
            },
            onQuit: { info in
                service.terminatePortOwner(info, force: false)
            },
            onForceQuit: { info in
                portToForceQuit = info
            }
        )
        .confirmationDialog(
            "Force quit \(portToForceQuit?.processName ?? "Listener")?",
            isPresented: Binding(
                get: { portToForceQuit != nil },
                set: { if !$0 { portToForceQuit = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let port = portToForceQuit {
                Button("Force quit", role: .destructive) {
                    service.terminatePortOwner(port, force: true)
                    portToForceQuit = nil
                }
            }
            Button("Cancel", role: .cancel) { portToForceQuit = nil }
        } message: {
            if let port = portToForceQuit {
                Text("Force quit \(port.processName) (PID \(String(port.pid))) listening on port \(String(port.port))? Unsaved work or connections will end immediately.")
            }
        }
    }
}

struct ListeningPortsInspectorSection: View {
    let ports: [ListeningPortInfo]
    let hasScanned: Bool
    @Binding var filterText: String
    let onCopyURL: (ListeningPortInfo) -> Void
    let onQuit: (ListeningPortInfo) -> Void
    let onForceQuit: (ListeningPortInfo) -> Void

    private var filteredPorts: [ListeningPortInfo] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return ports }
        return ports.filter { info in
            String(info.port).contains(q)
                || info.processName.lowercased().contains(q)
                || (info.frameworkHint?.lowercased().contains(q) ?? false)
                || (info.parentProcessName?.lowercased().contains(q) ?? false)
                || info.parentChain.contains { $0.localizedCaseInsensitiveContains(q) }
                || (info.workingDirectory?.lastPathComponent.lowercased().contains(q) ?? false)
                || info.bindAddress.lowercased().contains(q)
        }
    }

    var body: some View {
        if !hasScanned && ports.isEmpty {
            LoadingRow("Reading listening ports…")
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, UI.spaceLG)
        } else if ports.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "network.slash")
                    .font(.system(size: 14))
                    .foregroundStyle(UI.textTertiary)
                Text("No local TCP services are currently listening")
                    .font(UI.secondaryFont)
                    .foregroundStyle(UI.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 14)
        } else {
            VStack(spacing: 0) {
                if filteredPorts.isEmpty {
                    Text("No listening ports match \"\(filterText)\"")
                        .font(UI.secondaryFont)
                        .foregroundStyle(UI.textTertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                } else {
                    ForEach(Array(filteredPorts.enumerated()), id: \.element.id) { index, info in
                        portRow(info, isAlternate: !index.isMultiple(of: 2))
                        if index < filteredPorts.count - 1 {
                            PanelDivider(inset: 44)
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous)
                    .strokeBorder(UI.controlBorder.opacity(0.5), lineWidth: 1)
            )
        }
    }

    private func portRow(_ info: ListeningPortInfo, isAlternate: Bool) -> some View {
        let isSelf = info.pid == ProcessInfo.processInfo.processIdentifier
        return HStack(spacing: 10) {
            portAppIcon(for: info)

            Text(":\(String(info.port))")
                .font(.system(size: 12, weight: .semibold, design: .monospaced).monospacedDigit())
                .foregroundStyle(UI.statsAccent)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(UI.statsAccent.opacity(0.14)))

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(info.processName)
                        .font(UI.bodyMediumFont)
                        .foregroundStyle(UI.textPrimary)
                        .lineLimit(1)

                    if let framework = info.frameworkHint {
                        BadgePill(framework, isAccent: true)
                    }

                    if info.isExposedToLAN {
                        HStack(spacing: 3) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 8.5))
                            Text("LAN · \(info.bindAddress)")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        }
                        .foregroundStyle(UI.caffeinateAccent)     // icon and amber text carry it; no capsule
                        .actionTooltip("Listening on \(info.bindAddress), reachable from other devices on your network")
                    } else {
                        Text(info.bindAddress)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(UI.textTertiary)
                    }

                    Text("PID \(String(info.pid))")
                        .font(.system(size: 10, design: .monospaced).monospacedDigit())
                        .foregroundStyle(UI.textTertiary)
                }

                let chain = (info.parentChain + [info.processName]).joined(separator: " → ")
                Text(info.parentChain.isEmpty ? "Parent process unavailable" : "Started by · \(chain)")
                    .font(UI.captionFont)
                    .foregroundStyle(UI.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(info.parentChain.isEmpty ? "macOS did not return a parent for this process."
                          : "\(chain)\nThe apps that started this process. macOS hands a process over to the system once the app that started it quits.")

                HStack(spacing: 8) {
                    if let dir = info.workingDirectory, dir.path != "/" {
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([dir])
                        } label: {
                            Label(dir.lastPathComponent, systemImage: "folder")
                                .font(UI.captionFont)
                                .foregroundStyle(UI.textSecondary)
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        .actionTooltip("Reveal \(dir.path) in Finder")
                    }

                    if let uptime = info.uptimeSeconds {
                        Text("Up \(SystemStatsFormatting.formatUptime(uptime))")
                            .font(UI.captionFont.monospacedDigit())
                            .foregroundStyle(UI.textTertiary)
                    }
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 4) {
                if let url = URL(string: info.urlString), info.urlString.hasPrefix("http") {
                    ActionIconButton(
                        id: "stats.port.open.\(info.id)",
                        symbol: "safari",
                        label: "Open \(info.urlString) in browser"
                    ) {
                        NSWorkspace.shared.open(url)
                    }
                }

                ActionIconButton(
                    id: "stats.port.copy.\(info.id)",
                    symbol: "doc.on.doc",
                    label: "Copy \(info.urlString)"
                ) {
                    onCopyURL(info)
                }

                if let dir = info.workingDirectory, dir.path != "/" {
                    ActionIconButton(
                        id: "stats.port.reveal.\(info.id)",
                        symbol: "folder",
                        label: "Reveal project folder in Finder"
                    ) {
                        NSWorkspace.shared.activateFileViewerSelecting([dir])
                    }
                }

                if !isSelf {
                    Button("Stop") {
                        onQuit(info)
                    }
                    .buttonStyle(PanelButtonStyle())
                    .actionTooltip("Send quit signal to \(info.processName) (PID \(info.pid))")

                    ActionIconButton(
                        id: "stats.port.force.\(info.id)",
                        symbol: "bolt.slash",
                        label: "Force quit \(info.processName)",
                        tint: UI.stateError,
                        isDestructive: true
                    ) {
                        onForceQuit(info)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, UI.spaceSM)
        .background(isAlternate ? UI.surfaceRaised.opacity(0.15) : Color.clear)
    }

    @ViewBuilder
    private func portAppIcon(for info: ListeningPortInfo) -> some View {
        if let image = PortAppIconCache.shared.image(for: info) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: 18, height: 18)
        } else {
            Image(systemName: "network")
                .font(.system(size: 13))
                .foregroundStyle(UI.statsAccent)
                .frame(width: 18, height: 18)
        }
    }
}

@MainActor
private final class PortAppIconCache {
    static let shared = PortAppIconCache()

    private let images = NSCache<NSString, NSImage>()

    private init() {
        images.countLimit = 128
    }

    func image(for info: ListeningPortInfo) -> NSImage? {
        if let bundleURL = info.bundleURL {
            let key = "bundle:\(bundleURL.standardizedFileURL.path)" as NSString
            if let image = images.object(forKey: key) { return image }

            let image = NSWorkspace.shared.icon(forFile: bundleURL.path)
            images.setObject(image, forKey: key)
            return image
        }

        guard let iconURL = info.iconURL else { return nil }
        let key = "url:\(iconURL.standardizedFileURL.path)" as NSString
        if let image = images.object(forKey: key) { return image }
        guard let image = NSImage(contentsOf: iconURL) else { return nil }
        images.setObject(image, forKey: key)
        return image
    }
}

// MARK: - Orphaned Dev Processes Inspector Section

struct OrphanedProcessesInspectorSection: View {
    let processes: [DevProcessInfo]
    let hasScanned: Bool
    @Binding var filterText: String
    let onQuit: (DevProcessInfo) -> Void
    let onForceQuit: (DevProcessInfo) -> Void

    private var filteredOrphans: [DevProcessInfo] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return processes }
        return processes.filter { proc in
            proc.name.lowercased().contains(q)
                || proc.runtime.lowercased().contains(q)
                || proc.commandHint.lowercased().contains(q)
                || String(proc.pid).contains(q)
                || (proc.workingDirectory?.lastPathComponent.lowercased().contains(q) ?? false)
        }
    }

    var body: some View {
        if !hasScanned && processes.isEmpty {
            LoadingRow("Reading orphaned developer processes…")
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, UI.spaceLG)
        } else if processes.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(UI.lokiGreen)
                Text("No orphaned developer processes running in the background")
                    .font(UI.secondaryFont)
                    .foregroundStyle(UI.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 14)
        } else {
            VStack(spacing: 0) {
                if filteredOrphans.isEmpty {
                    Text("No orphaned processes match \"\(filterText)\"")
                        .font(UI.secondaryFont)
                        .foregroundStyle(UI.textTertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                } else {
                    ForEach(Array(filteredOrphans.enumerated()), id: \.element.id) { index, proc in
                        orphanRow(proc, isAlternate: !index.isMultiple(of: 2))
                        if index < filteredOrphans.count - 1 {
                            PanelDivider(inset: 36)
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous)
                    .strokeBorder(UI.controlBorder.opacity(0.5), lineWidth: 1)
            )
        }
    }

    private func orphanRow(_ proc: DevProcessInfo, isAlternate: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "terminal.fill")
                .font(.system(size: 12.5))
                .foregroundStyle(UI.caffeinateAccent)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(proc.name)
                        .font(UI.bodyMediumFont)
                        .foregroundStyle(UI.textPrimary)
                        .lineLimit(1)

                    BadgePill(proc.runtime, isAccent: true)

                    Text("PID \(String(proc.pid))")
                        .font(.system(size: 10, design: .monospaced).monospacedDigit())
                        .foregroundStyle(UI.textTertiary)
                }

                DevProcessDetailLine(proc: proc)
            }

            Spacer(minLength: 8)

            Text("Up \(SystemStatsFormatting.formatUptime(proc.uptimeSeconds))")
                .font(UI.captionFont.monospacedDigit())
                .foregroundStyle(UI.textTertiary)
                .frame(width: 68, alignment: .trailing)

            Text(String(format: "%.1f%%", proc.cpuPercent))
                .font(UI.monoFont.monospacedDigit())
                .foregroundStyle(proc.cpuPercent > 10.0 ? UI.caffeinateAccent : UI.textSecondary)
                .frame(width: 56, alignment: .trailing)

            Text(SystemStatsFormatting.formatBytes(proc.physFootprintBytes))
                .font(UI.monoFont.monospacedDigit())
                .foregroundStyle(UI.textPrimary)
                .frame(width: 72, alignment: .trailing)

            HStack(spacing: 6) {
                if let dir = proc.workingDirectory, dir.path != "/" {
                    ActionIconButton(
                        id: "stats.orphan.reveal.\(proc.pid)",
                        symbol: "folder",
                        label: "Reveal working folder in Finder"
                    ) {
                        NSWorkspace.shared.activateFileViewerSelecting([dir])
                    }
                }

                Button("Quit") {
                    onQuit(proc)
                }
                .buttonStyle(PanelButtonStyle())
                .actionTooltip("Send quit signal to \(proc.name) (PID \(proc.pid))")

                ActionIconButton(
                    id: "stats.orphan.force.\(proc.pid)",
                    symbol: "bolt.slash",
                    label: "Force quit \(proc.name)",
                    tint: UI.stateError,
                    isDestructive: true
                ) {
                    onForceQuit(proc)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, UI.spaceSM)
        .background(isAlternate ? UI.surfaceRaised.opacity(0.15) : Color.clear)
    }
}
