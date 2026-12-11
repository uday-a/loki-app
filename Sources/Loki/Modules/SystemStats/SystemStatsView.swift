import AppKit
import Charts
import SwiftUI

/// Real-time hardware telemetry dashboard with live scrolling area charts,
/// per-core CPU load bars, Unified Memory allocation donut, and network throughput.
public struct SystemStatsView: View {
    @Bindable private var service: SystemStatsService
    @State private var portsFilter: String = ""
    @State private var orphanFilter: String = ""
    @State private var appFilter: String = ""
    @State private var procToForceQuit: ProcessMetric? = nil
    @State private var portToForceQuit: ListeningPortInfo? = nil
    @State private var orphanToForceQuit: DevProcessInfo? = nil
    @State private var isConfirmingCleanOrphans: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init() {
        self.init(service: .shared)
    }

    init(service: SystemStatsService) {
        self.service = service
    }

    public var body: some View {
        DetailPageScaffold(
            title: "System Stats",
            subtitle: service.selectedPageTab == .thermalsPower ? "Temperatures, fan speeds, and power use." : "Live CPU, memory, and network activity.",
            tint: UI.statsAccent,
            isFullWidth: true,
            trailing: {
                HStack(spacing: 8) {
                    if service.selectedPageTab != .thermalsPower {
                        SystemStatsHeaderPills(
                            selfCost: service.selfCost,
                            thermal: service.thermal,
                            powerDetails: service.powerDetails,
                            battery: service.battery,
                            hasBattery: service.hasBatterySample
                        )
                    }

                    // On = sampling live; off = paused. Same switch as the module pages.
                    ModuleSwitch(
                        "Live monitoring",
                        isOn: Binding(get: { !service.isPaused }, set: { service.setPaused(!$0) }),
                        tooltip: service.isPaused ? "Resume live hardware monitoring" : "Pause telemetry sampling"
                    )
                }
            }
        ) {
            if let feedback = service.feedbackMessage {
                AutoDismissBanner(
                    id: "stats.feedback",
                    icon: "checkmark.circle.fill",
                    tint: UI.lokiGreen,
                    message: feedback
                ) {
                    withAnimation(reduceMotion ? nil : UI.Motion.quick) {
                        service.feedbackMessage = nil
                    }
                }
            }

            switch service.selectedPageTab {
            case .overview:
                cpuPerformanceCard
                OverviewColumns(primaryFraction: 0.52) {
                    memoryCard
                } secondary: {
                    networkCard
                }
                pageMemoryCard

                // Live Hardware, Power, Ports & Orphans Summary Strip
                OverviewHardwarePortsSummaryCard(
                    thermal: service.thermal,
                    power: service.powerDetails,
                    battery: service.battery,
                    hasBattery: service.hasBatterySample,
                    hasScannedPorts: service.hasScannedPorts,
                    hasScannedOrphans: service.hasScannedOrphans,
                    ports: service.listeningPorts,
                    orphans: service.orphanedProcesses,
                    onSelectTab: { tab in
                        withAnimation(reduceMotion ? nil : UI.Motion.quick) {
                            service.selectedPageTab = tab
                        }
                    }
                )

            case .thermalsPower:
                ThermalsAndPowerTabContent(
                    thermal: service.thermal,
                    power: service.powerDetails,
                    battery: service.battery,
                    hasBattery: service.hasBatterySample,
                    selfCost: service.selfCost,
                    bluetoothDevices: service.bluetoothDevices
                )

            case .ports:
                portsTabCard
                ListenerScopeSummary(ports: service.listeningPorts)

            case .appsAndOrphans:
                orphansTabCard
                applicationsTabCard
            }
        }
        .pageNavigation(selection: service.selectedPageTab.rawValue) {
            PageTabs(label: "System Stats views", items: SystemStatsPageTab.allCases,
                     selection: $service.selectedPageTab, title: pageTabTitle)
        }
        .confirmationDialog(
            "Force quit \(procToForceQuit?.name ?? "Application")?",
            isPresented: Binding(
                get: { procToForceQuit != nil },
                set: { if !$0 { procToForceQuit = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Force quit", role: .destructive) {
                if let proc = procToForceQuit {
                    service.terminateProcess(proc, force: true)
                    procToForceQuit = nil
                }
            }
            Button("Cancel", role: .cancel) {
                procToForceQuit = nil
            }
        } message: {
            Text("Are you sure you want to force quit \(procToForceQuit?.name ?? "this application") (PID \(String(procToForceQuit?.id ?? 0)))? Any unsaved work or state will be lost immediately.")
        }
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
            Button("Cancel", role: .cancel) {
                portToForceQuit = nil
            }
        } message: {
            if let port = portToForceQuit {
                Text("Force quit \(port.processName) (PID \(String(port.pid))) listening on port \(String(port.port))? Unsaved work or connections will end immediately.")
            }
        }
        .confirmationDialog(
            "Force quit \(orphanToForceQuit?.name ?? "Process")?",
            isPresented: Binding(
                get: { orphanToForceQuit != nil },
                set: { if !$0 { orphanToForceQuit = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let orphan = orphanToForceQuit {
                Button("Force quit", role: .destructive) {
                    service.terminateOrphanProcess(orphan, force: true)
                    orphanToForceQuit = nil
                }
            }
            Button("Cancel", role: .cancel) {
                orphanToForceQuit = nil
            }
        } message: {
            if let orphan = orphanToForceQuit {
                Text("Force quit orphaned \(orphan.runtime) process \(orphan.name) (PID \(String(orphan.pid)))?")
            }
        }
        .alert("Clean all orphaned dev processes?", isPresented: $isConfirmingCleanOrphans) {
            Button("Clean all", role: .destructive) {
                service.cleanAllOrphanProcesses(force: false)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            let count = service.orphanedProcesses.count
            let totalBytes = service.orphanedProcesses.reduce(UInt64(0)) { $0 + $1.physFootprintBytes }
            Text("Send a quit signal to \(count) orphaned dev \(count == 1 ? "process" : "processes") using \(SystemStatsFormatting.formatBytes(totalBytes)) RAM? Loki and its local model server are excluded.")
        }
    }

    // MARK: - CPU Performance & Scrolling Area Graph

    private var cpuPerformanceCard: some View {
        let cpu = service.cpu
        let latest = cpu.history.last?.timestamp ?? .now
        let start = min(cpu.history.first?.timestamp ?? latest, latest.addingTimeInterval(-60))
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Label("CPU activity", systemImage: "cpu").font(UI.cardTitleFont)
                    Text(cpu.history.last.map { String(format: "%.1f%%", $0.value) } ?? "00.0%")
                        .font(UI.leadFont.monospacedDigit())
                        .contentTransition(.numericText())
                        .animation(reduceMotion ? nil : UI.Motion.quick, value: cpu.history.last?.value)
                        .redacted(reason: cpu.history.isEmpty ? .placeholder : [])
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    Text(String(format: "User %.1f%%", cpu.userPercent))
                    Text(String(format: "System %.1f%%", cpu.systemPercent))
                }
                .font(UI.secondaryFont.monospacedDigit()).foregroundStyle(UI.textSecondary)
                .redacted(reason: cpu.history.isEmpty ? .placeholder : [])
            }
            Chart(cpu.history) { sample in
                AreaMark(x: .value("Time", sample.timestamp), y: .value("CPU usage", sample.value))
                    .foregroundStyle(UI.statsAccent.opacity(0.14))
                LineMark(x: .value("Time", sample.timestamp), y: .value("CPU usage", sample.value))
                    .lineStyle(StrokeStyle(lineWidth: 2, lineJoin: .round))
                    .foregroundStyle(UI.statsAccent)
                if sample.id == cpu.history.last?.id {
                    PointMark(x: .value("Time", sample.timestamp), y: .value("CPU usage", sample.value))
                        .symbolSize(28).foregroundStyle(UI.statsAccent)
                }
            }
            .chartXScale(domain: start...latest)
            .chartYScale(domain: 0...100)
            .chartYAxis {
                AxisMarks(position: .leading, values: [0.0, 50.0, 100.0]) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [2, 4]))
                    if let number = value.as(Double.self) { AxisValueLabel { Text("\(Int(number))%") } }
                }
            }
            .chartXAxis(.hidden)
            .frame(height: 110)
            .overlay {
                if cpu.history.count < 2 {
                    if service.isPaused {
                        Text("Monitoring paused")
                            .font(UI.captionFont).foregroundStyle(UI.textSecondary)
                    } else {
                        LoadingRow("Reading CPU history…")
                    }
                }
            }
            if !cpu.corePercents.isEmpty {
                HStack {
                    Text("\(cpu.corePercents.count) CPU cores")
                    Spacer()
                    Text("Current load")
                }
                .font(UI.captionFont).foregroundStyle(UI.textSecondary)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4),
                                         count: min(18, cpu.corePercents.count)), spacing: 6) {
                    ForEach(cpu.corePercents.indices, id: \.self) { index in
                        let load = cpu.corePercents[index]
                        VStack(spacing: 3) {
                            GeometryReader { geometry in
                                ZStack(alignment: .bottom) {
                                    RoundedRectangle(cornerRadius: 2).fill(UI.insetFill)
                                    RoundedRectangle(cornerRadius: 2).fill(UI.statsAccent)
                                        .frame(height: geometry.size.height * CGFloat(min(100, max(0, load))) / 100)
                                }
                            }
                            .frame(height: 25)
                            Text("\(index + 1)").font(UI.captionFont.monospacedDigit()).foregroundStyle(UI.textSecondary)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(String(format: "Core %d, %.1f percent", index + 1, load))
                    }
                }
            }
        }
        .moduleLead()
    }

    // MARK: - Unified Memory Card

    private var memoryCard: some View {
        let m = service.memory
        return ModuleSection("Unified memory", symbol: "memorychip") {
            if m.totalBytes > 0 {
                HStack(alignment: .firstTextBaseline) {
                    Text(m.usedFormatted).font(UI.titleFont.monospacedDigit())
                    Text("of \(m.totalFormatted)").font(UI.captionFont).foregroundStyle(UI.textSecondary)
                    Spacer()
                    Label(m.pressure.rawValue, systemImage: "gauge.with.dots.needle.50percent")
                        .font(UI.captionFont).foregroundStyle(m.pressure.color)
                        .accessibilityLabel("Memory pressure \(m.pressure.rawValue)")
                }
                SegmentedDistributionBar(segments: [
                    .init(id: "active", value: Double(m.activeBytes), color: UI.statsAccent, label: "Active"),
                    .init(id: "wired", value: Double(m.wiredBytes), color: UI.writingAccent, label: "Wired"),
                    .init(id: "compressed", value: Double(m.compressedBytes), color: UI.caffeinateAccent, label: "Compressed"),
                    .init(id: "available", value: Double(m.freeBytes + m.inactiveBytes), color: UI.lokiGreen, label: "Available")
                ], height: 6)
                .accessibilityElement()
                .accessibilityLabel("Memory in use")
                memoryRow(label: "Active", bytes: m.activeBytes, color: UI.statsAccent)
                memoryRow(label: "Wired", bytes: m.wiredBytes, color: UI.writingAccent)
                memoryRow(label: "Compressed", bytes: m.compressedBytes, color: UI.caffeinateAccent)
                memoryRow(label: "Available", bytes: m.freeBytes + m.inactiveBytes, color: UI.lokiGreen)
            } else {
                LoadingRow("Reading memory…")
            }
        }
    }

    private func memoryRow(label: String, bytes: UInt64, color: Color) -> some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label)
                .font(UI.captionFont)
                .foregroundStyle(UI.textSecondary)
            Spacer()
            Text(SystemStatsFormatting.formatBytes(bytes))
                .font(UI.captionFont.monospacedDigit())
                .foregroundStyle(UI.textPrimary)
        }
    }

    // MARK: - Page Memory & Virtual Swap Card

    private var pageMemoryCard: some View {
        let m = service.memory
        let summary = m.totalBytes == 0 ? "Reading swap…" : "\(m.swapFormatted) of \(m.swapTotalFormatted)"
        return ModuleDisclosure("Swap and paging", symbol: "internaldrive", summary: summary) {
            if m.totalBytes > 0 {
                HStack {
                    Text(m.isActivelyPaging ? "Paging active" : "Paging idle").font(UI.cardTitleFont)
                    Spacer()
                    Text("Swap used · \(m.swapFormatted)").monospacedDigit()
                }
                if m.swapTotalBytes > 0 {
                    ProgressView(value: Double(min(m.swapUsedBytes, m.swapTotalBytes)), total: Double(m.swapTotalBytes))
                        .tint(UI.caffeinateAccent).accessibilityLabel("Swap allocation")
                }
                HStack {
                    Label("\(m.pageinsCount.formatted()) page-ins", systemImage: "arrow.down.to.line")
                    Spacer()
                    Label("\(m.pageoutsCount.formatted()) page-outs", systemImage: "arrow.up.to.line")
                }
                .font(UI.secondaryFont.monospacedDigit()).foregroundStyle(UI.textSecondary)
            } else {
                LoadingRow("Reading memory counters…")
            }
        }
    }

    // MARK: - Network Bandwidth Card

    private var networkCard: some View {
        let net = service.network
        let latest = net.history.last?.timestamp ?? .now
        let start = min(net.history.first?.timestamp ?? latest, latest.addingTimeInterval(-60))
        return ModuleSection("Network throughput", symbol: "network") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Download", systemImage: "arrow.down").font(UI.captionFont).foregroundStyle(UI.lokiGreen)
                    Text(net.history.last?.downFormatted ?? "0 KB/s").font(UI.titleFont.monospacedDigit())
                        .contentTransition(.numericText())
                        .animation(reduceMotion ? nil : UI.Motion.quick, value: net.history.last?.downBytesPerSec)
                        .redacted(reason: net.history.isEmpty ? .placeholder : [])
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Label("Upload", systemImage: "arrow.up").font(UI.captionFont).foregroundStyle(UI.statsAccent)
                    Text(net.history.last?.upFormatted ?? "0 KB/s").font(UI.titleFont.monospacedDigit())
                        .contentTransition(.numericText())
                        .animation(reduceMotion ? nil : UI.Motion.quick, value: net.history.last?.upBytesPerSec)
                        .redacted(reason: net.history.isEmpty ? .placeholder : [])
                }
            }
            Chart(net.history) { sample in
                LineMark(x: .value("Time", sample.timestamp), y: .value("Bytes per second", sample.downBytesPerSec),
                         series: .value("Direction", "Download")).foregroundStyle(UI.lokiGreen)
                LineMark(x: .value("Time", sample.timestamp), y: .value("Bytes per second", sample.upBytesPerSec),
                         series: .value("Direction", "Upload")).foregroundStyle(UI.statsAccent)
                    .lineStyle(StrokeStyle(lineWidth: 1.6, dash: [4, 2]))
                if sample.id == net.history.last?.id {
                    PointMark(x: .value("Time", sample.timestamp), y: .value("Bytes per second", sample.downBytesPerSec))
                        .symbolSize(18).foregroundStyle(UI.lokiGreen)
                    PointMark(x: .value("Time", sample.timestamp), y: .value("Bytes per second", sample.upBytesPerSec))
                        .symbolSize(18).foregroundStyle(UI.statsAccent)
                }
            }
            .chartXScale(domain: start...latest)
            .chartYScale(domain: 0...max(1, net.history.map { max($0.downBytesPerSec, $0.upBytesPerSec) }.max() ?? 0))
            .chartLegend(.hidden).chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(values: .automatic(desiredCount: 2)) { mark in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [2, 4]))
                    if let amount = mark.as(Double.self) {
                        AxisValueLabel { Text(NetworkSnapshot.formatRate(amount)) }
                    }
                }
            }
            .frame(height: 82)
            .overlay {
                if net.history.count < 2 {
                    if service.isPaused {
                        Text("Monitoring paused")
                            .font(UI.captionFont).foregroundStyle(UI.textSecondary)
                    } else {
                        LoadingRow("Reading network throughput…")
                    }
                }
            }
            Text(net.interfaceName).font(UI.captionFont.monospacedDigit()).foregroundStyle(UI.textSecondary)
        }
    }

    // MARK: - Top Consuming Processes (Activity Monitor Table Style)

    private var filteredProcesses: [ProcessMetric] {
        var list = service.allProcesses.isEmpty ? service.topProcesses : service.allProcesses
        let q = appFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            list = list.filter {
                $0.name.lowercased().contains(q) ||
                String($0.id).contains(q) ||
                ($0.bundleIdentifier?.lowercased().contains(q) ?? false)
            }
        }
        list.sort(by: service.processSortOrder.comparator)
        return list
    }

    private func pageTabTitle(for tab: SystemStatsPageTab) -> String {
        switch tab {
        case .overview, .thermalsPower:
            return tab.title
        case .ports:
            return service.listeningPorts.isEmpty ? tab.title : "\(tab.title) (\(String(service.listeningPorts.count)))"
        case .appsAndOrphans:
            return service.orphanedProcesses.isEmpty ? tab.title : "Apps · \(service.orphanedProcesses.count) orphaned"
        }
    }

    private var portsTabCard: some View {
        SectionCard(title: "Listening ports", symbol: "network") {
            VStack(alignment: .leading, spacing: UI.spaceMD) {
                HStack(spacing: 8) {
                    filterField(placeholder: "Filter ports, frameworks, or apps…",
                                text: $portsFilter, id: "system-stats-clear-ports-filter")
                    Spacer(minLength: 8)
                    ActionIconButton(
                        id: "stats.ports.refresh",
                        symbol: "arrow.clockwise",
                        label: "Refresh listening ports",
                        isLoading: service.isRefreshingExtended
                    ) {
                        service.refreshExtendedTelemetryNow()
                    }
                }

                ListeningPortsInspectorSection(
                    ports: service.listeningPorts,
                    hasScanned: service.hasScannedPorts,
                    filterText: $portsFilter,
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
            }
        }
    }

    private var orphansTabCard: some View {
        SectionCard(title: "Orphaned processes", symbol: "exclamationmark.triangle") {
            VStack(alignment: .leading, spacing: UI.spaceMD) {
                HStack(spacing: 8) {
                    filterField(placeholder: "Filter orphaned processes…",
                                text: $orphanFilter, id: "system-stats-clear-orphan-filter")
                    Spacer(minLength: 8)
                    ActionIconButton(
                        id: "stats.orphans.refresh",
                        symbol: "arrow.clockwise",
                        label: "Refresh orphaned dev processes",
                        isLoading: service.isRefreshingExtended
                    ) {
                        service.refreshExtendedTelemetryNow()
                    }
                    if !service.orphanedProcesses.isEmpty {
                        Button("Clean all…") {
                            isConfirmingCleanOrphans = true
                        }
                        .buttonStyle(PanelButtonStyle(isDestructive: true))
                        .actionTooltip("Send quit signal to all orphaned developer processes")
                    }
                }

                OrphanedProcessesInspectorSection(
                    processes: service.orphanedProcesses,
                    hasScanned: service.hasScannedOrphans,
                    filterText: $orphanFilter,
                    onQuit: { proc in
                        service.terminateOrphanProcess(proc, force: false)
                    },
                    onForceQuit: { proc in
                        orphanToForceQuit = proc
                    }
                )
            }
        }
    }

    private var applicationsTabCard: some View {
        SectionCard(title: "Active apps", symbol: "macwindow") {
            VStack(alignment: .leading, spacing: UI.spaceMD) {
                HStack(spacing: 8) {
                    filterField(placeholder: "Filter applications…", text: $appFilter, id: "system-stats-clear-app-filter")
                    Spacer(minLength: 8)
                    Picker("Sort", selection: $service.processSortOrder) {
                        ForEach(ProcessSortOrder.allCases) { order in
                            Text(order.title).tag(order)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 240)
                    .actionTooltip(service.processSortOrder.tooltip)
                }

                applicationsTableContent
            }
        }
    }

    private func filterField(placeholder: String, text: Binding<String>, id: String) -> some View {
        SearchFieldWell(placeholder, text: text,
                        clearID: id, clearLabel: "Clear filter", surface: .compact)
            .frame(minWidth: 160, maxWidth: 240)
    }

    @ViewBuilder
    private var applicationsTableContent: some View {
            if service.topProcesses.isEmpty {
                LoadingRow("Reading running applications…")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 16)
            } else {
                VStack(spacing: 0) {

                    // Column Header Row
                    HStack(spacing: 12) {
                        Button {
                            service.processSortOrder = .name
                        } label: {
                            HStack(spacing: 4) {
                                Text("Process")
                                if service.processSortOrder == .name {
                                    Image(systemName: "chevron.down")
                                        .font(UI.captionFont.weight(.semibold))
                                }
                            }
                            .font(UI.captionFont)
                            .foregroundStyle(service.processSortOrder == .name ? UI.statsAccent : UI.textTertiary)
                        }
                        .buttonStyle(ScalePressButtonStyle())
                        .accessibilityAddTraits(service.processSortOrder == .name ? .isSelected : [])
                        .actionTooltip("Sort alphabetically by application name (A to Z)")

                        Spacer()

                        Button {
                            service.processSortOrder = .cpu
                        } label: {
                            HStack(spacing: 4) {
                                if service.processSortOrder == .cpu {
                                    Image(systemName: "chevron.down")
                                        .font(UI.captionFont.weight(.semibold))
                                }
                                Text("% CPU")
                            }
                            .font(UI.captionFont)
                            .foregroundStyle(service.processSortOrder == .cpu ? UI.statsAccent : UI.textTertiary)
                            .frame(width: 70, alignment: .trailing)
                        }
                        .buttonStyle(ScalePressButtonStyle())
                        .accessibilityAddTraits(service.processSortOrder == .cpu ? .isSelected : [])
                        .actionTooltip("Sort by highest CPU utilization")

                        Button {
                            service.processSortOrder = .memory
                        } label: {
                            HStack(spacing: 4) {
                                if service.processSortOrder == .memory {
                                    Image(systemName: "chevron.down")
                                        .font(UI.captionFont.weight(.semibold))
                                }
                                Text("Memory")
                            }
                            .font(UI.captionFont)
                            .foregroundStyle(service.processSortOrder == .memory ? UI.statsAccent : UI.textTertiary)
                            .frame(width: 80, alignment: .trailing)
                        }
                        .buttonStyle(ScalePressButtonStyle())
                        .accessibilityAddTraits(service.processSortOrder == .memory ? .isSelected : [])
                        .actionTooltip("Sort by highest RAM consumption")

                        Text("Actions")
                            .font(UI.captionFont)
                            .foregroundStyle(UI.textTertiary)
                            .frame(width: 96, alignment: .trailing)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .animation(reduceMotion ? nil : UI.Motion.quick, value: service.processSortOrder)
                    .background(UI.surfaceRaised.opacity(0.35))

                    Divider()

                    let procs = Array(filteredProcesses.prefix(16).enumerated())
                    if procs.isEmpty {
                        Text("No applications match \"\(appFilter)\"")
                            .font(UI.secondaryFont)
                            .foregroundStyle(UI.textTertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                    }
                    ForEach(procs, id: \.element.id) { index, proc in
                        HStack(spacing: 10) {
                            processIcon(for: proc)

                            Text(proc.name)
                                .font(UI.bodyMediumFont)
                                .foregroundStyle(UI.textPrimary)
                                .lineLimit(1)

                            if proc.isGame {
                                HStack(spacing: 3) {
                                    Image(systemName: "gamecontroller.fill")
                                        .font(.system(size: 8))
                                    Text("Game")
                                        .font(.system(size: 9, weight: .semibold))
                                }
                                .foregroundStyle(Color(red: 0.659, green: 0.522, blue: 0.969))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(
                                    Capsule()
                                        .fill(Color(red: 0.659, green: 0.522, blue: 0.969).opacity(0.15))
                                )
                                .actionTooltip("Gaming application")
                            }

                            Text("PID \(String(proc.id))")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(UI.textTertiary)

                            Spacer()

                            Text(String(format: "%.1f%%", proc.cpuPercent))
                                .font(UI.monoFont.monospacedDigit())
                                .foregroundStyle(proc.cpuPercent > 10.0 ? UI.statsAccent : UI.textPrimary)
                                .frame(width: 70, alignment: .trailing)

                            VStack(alignment: .trailing, spacing: 2) {
                                Text(proc.memoryBytes > 0 ? SystemStatsFormatting.formatBytes(proc.memoryBytes) : "–")
                                    .font(UI.monoFont.monospacedDigit()).foregroundStyle(UI.textSecondary)
                                if service.memory.totalBytes > 0 && proc.memoryBytes > 0 {
                                    ProgressView(value: Double(min(service.memory.totalBytes, proc.memoryBytes)), total: Double(service.memory.totalBytes))
                                        .progressViewStyle(.linear).tint(UI.statsAccent)
                                        .accessibilityLabel("Share of total RAM")
                                }
                            }
                            .frame(width: 80, alignment: .trailing)

                            // Process Lifecycle Controls: Quit & Force Quit
                            HStack(spacing: 6) {
                                if proc.id == ProcessInfo.processInfo.processIdentifier {
                                    Text("Current app")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(UI.textTertiary)
                                        .frame(maxWidth: .infinity, alignment: .trailing)
                                } else if proc.processIdentity != nil {
                                    Button("Quit") {
                                        service.terminateProcess(proc, force: false)
                                    }
                                    .buttonStyle(PanelButtonStyle())
                                    .actionTooltip("Gracefully request \(proc.name) to quit")

                                    ActionIconButton(
                                        id: "stats.forcequit.\(proc.id)",
                                        symbol: "bolt.slash",
                                        label: "Force quit \(proc.name)",
                                        tint: UI.stateError
                                    ) {
                                        procToForceQuit = proc
                                    }
                                } else {
                                    Text("Unavailable")
                                        .font(UI.captionFont)
                                        .foregroundStyle(UI.textTertiary)
                                        .accessibilityLabel("Process actions unavailable")
                                }
                            }
                            .frame(width: 96, alignment: .trailing)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(index.isMultiple(of: 2) ? Color.clear : UI.surfaceRaised.opacity(0.15))
                        .contextMenu {
                            if proc.id != ProcessInfo.processInfo.processIdentifier, proc.processIdentity != nil {
                                Button {
                                    service.terminateProcess(proc, force: false)
                                } label: {
                                    Label("Quit \(proc.name)", systemImage: "power")
                                }

                                Button(role: .destructive) {
                                    procToForceQuit = proc
                                } label: {
                                    Label("Force Quit \(proc.name)", systemImage: "bolt.slash")
                                }
                            }
                        }

                        if index < procs.count - 1 {
                            Divider()
                                .padding(.leading, 32)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(UI.controlBorder.opacity(0.4), lineWidth: 0.8)
                )
            }
    }

    @ViewBuilder
    private func processIcon(for proc: ProcessMetric) -> some View {
        if let icon = appIcon(for: proc) {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 18, height: 18)
        } else {
            Image(systemName: "app.fill")
                .font(.system(size: 13))
                .foregroundStyle(UI.statsAccent)
                .frame(width: 18, height: 18)
        }
    }

    private func appIcon(for proc: ProcessMetric) -> NSImage? {
        if let url = proc.iconURL {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        if let bundleId = proc.bundleIdentifier,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return nil
    }

    // MARK: - Helpers

    private func formatRate(_ bytesPerSec: Double) -> String {
        NetworkSnapshot.formatRate(bytesPerSec)
    }

    private func loadColor(_ load: Double) -> Color {
        if load > 80 {
            return UI.stateError
        } else if load > 50 {
            return UI.caffeinateAccent
        } else {
            return UI.statsAccent
        }
    }
}
