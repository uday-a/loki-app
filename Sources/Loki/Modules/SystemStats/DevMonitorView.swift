import AppKit
import SwiftUI

/// Dedicated developer telemetry page surfacing active AI coding agents,
/// local listening ports, running dev runtimes, and orphaned background processes.
public struct DevMonitorView: View {
    @Bindable private var service = SystemStatsService.shared
    @Bindable private var windowModel = MainWindowModel.shared
    @State private var filterText: String = ""
    @State private var agentToForceQuit: AgentSessionInfo? = nil
    @State private var portToForceQuit: ListeningPortInfo? = nil
    @State private var devProcToForceQuit: DevProcessInfo? = nil
    @State private var isConfirmingCleanOrphans: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    public init() {}

    public var body: some View {
        DetailPageScaffold(
            title: "Dev Monitor",
            subtitle: "Active AI agents, ports, and dev processes.",
            tint: UI.devMonitorAccent,
            isFullWidth: true,
            trailing: {
                HStack(spacing: 8) {
                    ActionIconButton(
                        id: "devmonitor.refresh",
                        symbol: "arrow.clockwise",
                        label: "Refresh developer processes and ports",
                        isLoading: service.isRefreshingExtended
                    ) {
                        service.refreshExtendedTelemetryNow()
                    }

                    // On = sampling live; off = paused. Same switch as the module pages.
                    ModuleSwitch(
                        "Live monitoring",
                        isOn: Binding(get: { !service.isPaused }, set: { service.setPaused(!$0) }),
                        tooltip: service.isPaused ? "Resume live developer monitoring" : "Pause developer monitoring"
                    )
                }
            }
        ) {
            if let feedback = service.feedbackMessage {
                AutoDismissBanner(
                    id: "devmonitor.feedback",
                    icon: "checkmark.circle.fill",
                    tint: UI.lokiGreen,
                    message: feedback
                ) {
                    withAnimation(reduceMotion ? nil : UI.Motion.quick) {
                        service.feedbackMessage = nil
                    }
                }
            }

            if service.selectedDevMonitorTab != .all && service.selectedDevMonitorTab != .agents {
                controlsCluster
            }

            switch service.selectedDevMonitorTab {
            case .all:
                let leadWithRuntimes = service.activeAgents.isEmpty && !service.devProcesses.isEmpty
                // Title first, filter top-right: same order as the other pages' leads.
                Group { if leadWithRuntimes { runtimeWorkloads } else { agentWorkloads } }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .topTrailing) { controlsCluster }
                    .moduleLead()
                OverviewColumns {
                    runtimeMemory
                } secondary: {
                    ModuleSection("Activity", symbol: "point.3.connected.trianglepath.dotted") { summaryStrip }
                }
                if leadWithRuntimes {
                    SectionCard { agentWorkloads }
                } else {
                    devProcessesCard
                }
                portsCard
                orphansCard
            case .agents:
                agentWorkloads
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .topTrailing) { controlsCluster }
                    .moduleLead()
            case .ports:
                portsCard
                ListenerScopeSummary(ports: service.listeningPorts)
            case .processes:
                devProcessesCard
                runtimeMemory
            case .orphans:
                orphansCard
            }

            quickJumpStrip
        }
        .pageNavigation(selection: service.selectedDevMonitorTab.rawValue) {
            PageTabs(label: "Dev Monitor views", items: DevMonitorTab.allCases,
                     selection: $service.selectedDevMonitorTab, title: tabTitle)
        }
        .confirmationDialog(
            "Force quit \(agentToForceQuit?.agentName ?? "Agent")?",
            isPresented: Binding(
                get: { agentToForceQuit != nil },
                set: { if !$0 { agentToForceQuit = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let agent = agentToForceQuit {
                Button("Force quit", role: .destructive) {
                    service.terminateAgentProcess(agent, force: true)
                    agentToForceQuit = nil
                }
            }
            Button("Cancel", role: .cancel) { agentToForceQuit = nil }
        } message: {
            if let agent = agentToForceQuit {
                Text("Force quit \(agent.agentName) (PID \(String(agent.pid)))? Any unsaved agent session state will be lost.")
            }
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
            Button("Cancel", role: .cancel) { portToForceQuit = nil }
        } message: {
            if let port = portToForceQuit {
                Text("Force quit \(port.processName) (PID \(String(port.pid))) listening on port \(String(port.port))?")
            }
        }
        .confirmationDialog(
            "Force quit \(devProcToForceQuit?.name ?? "Process")?",
            isPresented: Binding(
                get: { devProcToForceQuit != nil },
                set: { if !$0 { devProcToForceQuit = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let proc = devProcToForceQuit {
                Button("Force quit", role: .destructive) {
                    service.terminateOrphanProcess(proc, force: true)
                    devProcToForceQuit = nil
                }
            }
            Button("Cancel", role: .cancel) { devProcToForceQuit = nil }
        } message: {
            if let proc = devProcToForceQuit {
                Text("Force quit \(proc.runtime) process \(proc.name) (PID \(String(proc.pid)))?")
            }
        }
        .alert("Clean all orphaned dev processes?", isPresented: $isConfirmingCleanOrphans) {
            Button("Clean all orphans", role: .destructive) {
                service.cleanAllOrphanProcesses(force: false)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            let count = service.orphanedProcesses.count
            let totalBytes = service.orphanedProcesses.reduce(UInt64(0)) { $0 + $1.physFootprintBytes }
            Text("Send a quit signal to \(String(count)) orphaned dev \(count == 1 ? "process" : "processes") using \(SystemStatsFormatting.formatBytes(totalBytes)) RAM? Loki and its local model server are excluded.")
        }
    }

    // MARK: - Summary Strip

    private var runtimeMemory: some View {
        let byRuntime: [String: [DevProcessInfo]] = Dictionary(grouping: service.devProcesses, by: \.runtime)
        var groups: [(name: String, count: Int, bytes: UInt64)] = []
        for (name, processes) in byRuntime {
            let bytes = processes.reduce(UInt64(0)) { $0 + $1.physFootprintBytes }
            groups.append((name: name, count: processes.count, bytes: bytes))
        }
        groups.sort { lhs, rhs in
            if lhs.bytes == rhs.bytes { return lhs.name < rhs.name }
            return lhs.bytes > rhs.bytes
        }
        let total = groups.reduce(UInt64(0)) { $0 + $1.bytes }
        return ModuleSection("Memory by runtime", symbol: "memorychip") {
            if groups.isEmpty {
                if service.hasScannedOrphans {
                    HStack(spacing: 8) {
                        Image(systemName: "memorychip")
                            .font(.system(size: 14))
                            .foregroundStyle(UI.textTertiary)
                        Text("No running dev processes")
                            .font(UI.secondaryFont)
                            .foregroundStyle(UI.textSecondary)
                    }
                    .padding(.vertical, 10)
                } else {
                    LoadingRow("Reading developer processes…")
                }
            } else {
                ForEach(groups, id: \.name) { group in
                    Button {
                        filterText = group.name
                        service.selectedDevMonitorTab = .processes
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(group.name).font(UI.bodyMediumFont)
                                Text("\(group.count)").font(UI.captionFont).foregroundStyle(UI.textSecondary)
                                Spacer()
                                Text(SystemStatsFormatting.formatBytes(group.bytes)).font(UI.monoFont)
                                Image(systemName: "chevron.right").font(.caption2).accessibilityHidden(true)
                            }
                            // One group: scale against physical memory so the bar still means something.
                            let scale = groups.count > 1 ? total : ProcessInfo.processInfo.physicalMemory
                            if scale > 0 {
                                ProgressView(value: Double(min(group.bytes, scale)), total: Double(scale))
                                    .progressViewStyle(.linear).tint(UI.devMonitorAccent).accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .actionTooltip("Show \(group.name) processes")
                    .accessibilityLabel("\(group.name), \(group.count) processes, \(SystemStatsFormatting.formatBytes(group.bytes))")
                }
            }
        }
    }

    private var summaryStrip: some View {
        let agents = service.activeAgents
        let workingCount = agents.filter { $0.state == .working }.count
        let needsInputCount = agents.filter { $0.state == .needsInput }.count
        let ports = service.listeningPorts
        let lanCount = ports.filter(\.isExposedToLAN).count
        let devProcs = service.devProcesses
        let devBytes = devProcs.reduce(UInt64(0)) { $0 + $1.physFootprintBytes }
        let orphans = service.orphanedProcesses
        let orphanBytes = orphans.reduce(UInt64(0)) { $0 + $1.physFootprintBytes }

        return AdaptiveCardGrid(minimumColumnWidth: 120, maximumColumns: 2, spacing: UI.spaceSM) {
            summaryRow(.agents, "Sessions", "brain.head.profile", agents.count,
                       "\(workingCount) working · \(needsInputCount) waiting", scanned: service.hasScannedAgents)
            summaryRow(.ports, "Ports", "network", ports.count,
                       lanCount > 0 ? "\(lanCount) on LAN" : "Local listeners", scanned: service.hasScannedPorts)
            summaryRow(.processes, "Runtimes", "terminal", devProcs.count,
                       SystemStatsFormatting.formatBytes(devBytes), scanned: service.hasScannedOrphans)
            summaryRow(.orphans, "Orphans", "exclamationmark.triangle", orphans.count,
                       orphanBytes == 0 ? "Nothing to reclaim" : "\(SystemStatsFormatting.formatBytes(orphanBytes)) reclaimable", scanned: service.hasScannedOrphans)
        }
    }

    private func summaryRow(_ tab: DevMonitorTab, _ title: String, _ icon: String, _ count: Int, _ detail: String, scanned: Bool) -> some View {
        Button { service.selectedDevMonitorTab = tab } label: {
            HStack(spacing: 8) {
                Image(systemName: icon).frame(width: 17).foregroundStyle(UI.textSecondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(UI.cardTitleFont)
                    Text(detail)
                        .font(UI.captionFont.monospacedDigit()).foregroundStyle(UI.textSecondary)
                        .redacted(reason: scanned ? [] : .placeholder)
                }
                Spacer()
                Text(count.formatted()).font(UI.titleFont.monospaced())
                    .contentTransition(.numericText())
                    .animation(reduceMotion ? nil : UI.Motion.quick, value: count)
                    .redacted(reason: scanned ? [] : .placeholder)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(UI.textTertiary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(ScalePressButtonStyle())
        .actionTooltip("Show \(title.lowercased())")
    }

    // MARK: - Tabs & Filter Bar

    private func tabTitle(for tab: DevMonitorTab) -> String {
        let title: String
        let count: Int
        switch tab {
        case .all: return tab.title
        case .agents: (title, count) = ("Agents", service.activeAgents.count)
        case .ports: (title, count) = (tab.title, service.listeningPorts.count)
        case .processes: (title, count) = ("Processes", service.devProcesses.count)
        case .orphans: (title, count) = (tab.title, service.orphanedProcesses.count)
        }
        return count > 0 ? "\(title) (\(count))" : title
    }

    private var controlsCluster: some View {
        HStack(spacing: 8) {
            SearchFieldWell("Filter agents, ports, or PIDs…", text: $filterText,
                            clearID: "dev-monitor-clear-filter", clearLabel: "Clear filter", surface: .compact)
                .frame(minWidth: 180, maxWidth: 250)

            if !service.orphanedProcesses.isEmpty {
                Button("Clean all orphans…") {
                    isConfirmingCleanOrphans = true
                }
                .buttonStyle(PanelButtonStyle(isDestructive: true))
                .actionTooltip("Send quit signal to all orphaned developer processes")
            }
        }
    }

    // MARK: - AI Agents Card

    private var filteredAgents: [AgentSessionInfo] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return service.activeAgents }
        return service.activeAgents.filter { agent in
            agent.agentName.lowercased().contains(q)
                || agent.state.title.lowercased().contains(q)
                || (agent.sessionDetail?.lowercased().contains(q) ?? false)
                || (agent.projectDirectory?.lastPathComponent.lowercased().contains(q) ?? false)
                || String(agent.pid).contains(q)
                || agent.listeningPorts.contains(where: { String($0).contains(q) })
        }
    }

    private var agentWorkloads: some View {
        VStack(alignment: .leading, spacing: UI.spaceMD) {
            let count = service.activeAgents.count
            Text(service.hasScannedAgents ? "\(count) coding \(count == 1 ? "session" : "sessions")" : "Coding sessions")
                .font(UI.leadFont)
                .accessibilityAddTraits(.isHeader)
            if !service.hasScannedAgents && service.activeAgents.isEmpty {
                LoadingRow("Reading coding sessions…")
                    .padding(.vertical, 12)
            } else if service.activeAgents.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "brain.head.profile")
                        .font(.system(size: 14))
                        .foregroundStyle(UI.textTertiary)
                    Text("No active Claude Code, Codex, Cursor, Aider, Gemini, or OpenCode sessions detected")
                        .font(UI.secondaryFont)
                        .foregroundStyle(UI.textSecondary)
                }
                .padding(.vertical, 10)
            } else if filteredAgents.isEmpty {
                Text("No AI agent sessions match \"\(filterText)\"")
                    .font(UI.secondaryFont)
                    .foregroundStyle(UI.textTertiary)
                    .padding(.vertical, 10)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(filteredAgents.enumerated()), id: \.element.id) { index, agent in
                        agentRow(agent, isAlternate: !index.isMultiple(of: 2))
                        if index < filteredAgents.count - 1 {
                            PanelDivider(inset: 38)
                        }
                    }
                }
            }
        }
    }

    private func agentRow(_ agent: AgentSessionInfo, isAlternate: Bool) -> some View {
        let stateTint: Color = {
            switch agent.state {
            case .working: return UI.lokiGreen
            case .needsInput: return adaptiveAmber
            case .idle: return UI.textSecondary
            }
        }()

        return HStack(spacing: 10) {
            Image(systemName: agent.state == .needsInput ? "hand.raised.fill" : "brain.head.profile")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(stateTint)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(agent.agentName)
                        .font(UI.bodyMediumFont)
                        .foregroundStyle(UI.textPrimary)
                        .lineLimit(1)
                        .layoutPriority(1)

                    // Narrow windows drop children, then ports, then PID instead of wrapping them.
                    ViewThatFits(in: .horizontal) {
                        agentMeta(agent, tint: stateTint, showPID: true, showChildren: true, showPorts: true)
                        agentMeta(agent, tint: stateTint, showPID: true, showChildren: false, showPorts: true)
                        agentMeta(agent, tint: stateTint, showPID: true, showChildren: false, showPorts: false)
                        agentMeta(agent, tint: stateTint, showPID: false, showChildren: false, showPorts: false)
                    }
                }

                HStack(spacing: 8) {
                    if let dir = agent.projectDirectory, dir.path != "/" {
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([dir])
                        } label: {
                            Label(dir.lastPathComponent, systemImage: "folder")
                                .font(UI.captionFont)
                                .foregroundStyle(UI.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .buttonStyle(.plain)
                        .actionTooltip("Reveal \(dir.path) in Finder")
                        .layoutPriority(1)
                    }

                    if let detail = agent.sessionDetail, !detail.isEmpty {
                        Text(detail)
                            .font(UI.captionFont)
                            .foregroundStyle(UI.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(detail)
                    }
                }
            }
            // Name column is served before the Spacer, so it is never squeezed to half the row.
            .layoutPriority(1)
            // One full description for VoiceOver, whatever the row has room to show.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.accessibilityLabel(for: agent))

            Spacer(minLength: 8)

            uptimeAndCPU(uptime: agent.uptimeSeconds, cpu: agent.cpuPercent, hotAbove: 15.0)

            Text(SystemStatsFormatting.formatBytes(agent.physFootprintBytes))
                .font(UI.monoFont.monospacedDigit())
                .foregroundStyle(UI.textPrimary)
                .lineLimit(1)
                .frame(width: 72, alignment: .trailing)

            HStack(spacing: 6) {
                if let dir = agent.projectDirectory, dir.path != "/" {
                    ActionIconButton(
                        id: "dev.agent.reveal.\(String(agent.pid))",
                        symbol: "folder",
                        label: "Reveal project folder in Finder"
                    ) {
                        NSWorkspace.shared.activateFileViewerSelecting([dir])
                    }
                } else {
                    Color.clear.frame(width: 26, height: 26).accessibilityHidden(true)
                }

                if agent.pid != ProcessInfo.processInfo.processIdentifier {
                    Button("Quit") {
                        service.terminateAgentProcess(agent, force: false)
                    }
                    .buttonStyle(PanelButtonStyle())
                    .actionTooltip("Send quit signal to \(agent.agentName) (PID \(String(agent.pid)))")

                    ActionIconButton(
                        id: "dev.agent.force.\(String(agent.pid))",
                        symbol: "bolt.slash",
                        label: "Force quit \(agent.agentName)",
                        tint: UI.stateError,
                        isDestructive: true
                    ) {
                        agentToForceQuit = agent
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(isAlternate ? UI.surfaceRaised.opacity(0.15) : Color.clear)
    }

    private func agentMeta(_ agent: AgentSessionInfo, tint: Color, showPID: Bool, showChildren: Bool, showPorts: Bool) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 4) {
                Circle().fill(tint).frame(width: 5.5, height: 5.5)
                Text(agent.state.title)
                    .font(UI.captionFont)
            }
            .foregroundStyle(tint)

            if showPID {
                Text("PID \(String(agent.pid))")
                    .font(UI.monoFont.monospacedDigit())
                    .foregroundStyle(UI.textTertiary)
            }

            if showChildren && agent.childProcessCount > 0 {
                BadgePill("\(String(agent.childProcessCount)) \(agent.childProcessCount == 1 ? "child" : "children")")
            }

            if showPorts {
                ForEach(agent.listeningPorts, id: \.self) { port in
                    Text(":\(String(port))")
                        .font(UI.monoFont.weight(.semibold).monospacedDigit())
                        .foregroundStyle(UI.statsAccent)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(RoundedRectangle(cornerRadius: UI.keycapRadius, style: .continuous).fill(UI.statsAccent.opacity(0.14)))
                }
            }
        }
        .lineLimit(1)
        .fixedSize()
    }

    /// Uptime and CPU columns; dropped (not squeezed) when the row runs out of width.
    static func accessibilityLabel(for agent: AgentSessionInfo) -> String {
        var parts = [agent.agentName, agent.state.title, "PID \(agent.pid)"]
        if agent.childProcessCount > 0 { parts.append("\(agent.childProcessCount) \(agent.childProcessCount == 1 ? "child" : "children")") }
        if !agent.listeningPorts.isEmpty { parts.append("ports " + agent.listeningPorts.map(String.init).joined(separator: ", ")) }
        parts.append("up \(SystemStatsFormatting.formatUptime(agent.uptimeSeconds))")
        parts.append(String(format: "CPU %.1f percent", agent.cpuPercent))
        if let dir = agent.projectDirectory, dir.path != "/" { parts.append("in \(dir.lastPathComponent)") }
        if let detail = agent.sessionDetail, !detail.isEmpty { parts.append(detail) }
        return parts.joined(separator: ", ")
    }

    static func accessibilityLabel(for proc: DevProcessInfo) -> String {
        var parts = [proc.name, proc.runtime]
        if proc.isOrphaned { parts.append("orphaned") }
        parts.append("PID \(proc.pid)")
        if !proc.commandHint.isEmpty { parts.append(proc.commandHint) }
        parts.append("up \(SystemStatsFormatting.formatUptime(proc.uptimeSeconds))")
        parts.append(String(format: "CPU %.1f percent", proc.cpuPercent))
        if let dir = proc.workingDirectory, dir.path != "/" { parts.append("in \(dir.lastPathComponent)") }
        return parts.joined(separator: ", ")
    }

    private func uptimeAndCPU(uptime: TimeInterval, cpu: Double, hotAbove: Double) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                Text("Up \(SystemStatsFormatting.formatUptime(uptime))")
                    .font(UI.captionFont.monospacedDigit())
                    .foregroundStyle(UI.textTertiary)
                    .frame(width: 84, alignment: .trailing)

                Text(String(format: "%.1f%%", cpu))
                    .font(UI.monoFont.monospacedDigit())
                    .foregroundStyle(cpu > hotAbove ? UI.devMonitorAccent : UI.textSecondary)
                    .frame(width: 54, alignment: .trailing)
            }
            .lineLimit(1)
            .fixedSize()

            Color.clear.frame(width: 0, height: 0)
        }
        // Same priority as the name column and less flexible, so it is placed first: shown or dropped by row width alone, keeping columns aligned across rows.
        .layoutPriority(1)
        .accessibilityHidden(true)   // read as part of the row label
    }

    // MARK: - Ports & Orphans Cards

    private var portsCard: some View {
        SectionCard(title: "Listening ports", symbol: "network") {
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
        }
    }

    private var orphansCard: some View {
        SectionCard(title: "Orphaned processes", symbol: "exclamationmark.triangle") {
            OrphanedProcessesInspectorSection(
                processes: service.orphanedProcesses,
                hasScanned: service.hasScannedOrphans,
                filterText: $filterText,
                onQuit: { proc in
                    service.terminateOrphanProcess(proc, force: false)
                },
                onForceQuit: { proc in
                    devProcToForceQuit = proc
                }
            )
        }
    }

    // MARK: - Dev Processes Card

    private var filteredDevProcesses: [DevProcessInfo] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return service.devProcesses }
        return service.devProcesses.filter { proc in
            proc.name.lowercased().contains(q)
                || proc.runtime.lowercased().contains(q)
                || proc.commandHint.lowercased().contains(q)
                || String(proc.pid).contains(q)
                || (proc.workingDirectory?.lastPathComponent.lowercased().contains(q) ?? false)
        }
    }

    private var devProcessesCard: some View {
        SectionCard { runtimeWorkloads }
    }

    private var runtimeWorkloads: some View {
        VStack(alignment: .leading, spacing: UI.spaceMD) {
            let count = service.devProcesses.count
            Text(service.hasScannedOrphans ? "\(count) running \(count == 1 ? "runtime" : "runtimes")" : "Dev runtimes")
                .font(UI.titleFont)
                .accessibilityAddTraits(.isHeader)
            if !service.hasScannedOrphans && service.devProcesses.isEmpty {
                LoadingRow("Reading developer runtimes…")
                    .padding(.vertical, 12)
            } else if service.devProcesses.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "terminal")
                        .font(.system(size: 14))
                        .foregroundStyle(UI.textTertiary)
                    Text("No Node, Vite, Python, Cargo, or Ruby dev processes running")
                        .font(UI.secondaryFont)
                        .foregroundStyle(UI.textSecondary)
                }
                .padding(.vertical, 10)
            } else if filteredDevProcesses.isEmpty {
                Text("No dev processes match \"\(filterText)\"")
                    .font(UI.secondaryFont)
                    .foregroundStyle(UI.textTertiary)
                    .padding(.vertical, 10)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(filteredDevProcesses.enumerated()), id: \.element.id) { index, proc in
                        devProcessRow(proc, isAlternate: !index.isMultiple(of: 2))
                        if index < filteredDevProcesses.count - 1 {
                            PanelDivider(inset: 36)
                        }
                    }
                }
            }
        }
    }

    private func devProcessRow(_ proc: DevProcessInfo, isAlternate: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "terminal.fill")
                .font(.system(size: 12.5))
                .foregroundStyle(proc.isOrphaned ? adaptiveAmber : UI.devMonitorAccent)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(proc.name)
                        .font(UI.bodyMediumFont)
                        .foregroundStyle(UI.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .layoutPriority(1)

                    ViewThatFits(in: .horizontal) {
                        devProcessMeta(proc, showRuntime: true, showPID: true)
                        devProcessMeta(proc, showRuntime: true, showPID: false)
                        devProcessMeta(proc, showRuntime: !proc.isOrphaned, showPID: false)
                    }
                }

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
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([dir])
                        } label: {
                            Label(dir.lastPathComponent, systemImage: "folder")
                                .font(UI.captionFont)
                                .foregroundStyle(UI.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .buttonStyle(.plain)
                        .actionTooltip("Reveal \(dir.path) in Finder")
                    }
                }
            }
            // Name column is served before the Spacer, so it is never squeezed to half the row.
            .layoutPriority(1)
            // One full description for VoiceOver, whatever the row has room to show.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.accessibilityLabel(for: proc))

            Spacer(minLength: 8)

            uptimeAndCPU(uptime: proc.uptimeSeconds, cpu: proc.cpuPercent, hotAbove: 10.0)

            Text(SystemStatsFormatting.formatBytes(proc.physFootprintBytes))
                .font(UI.monoFont.monospacedDigit())
                .foregroundStyle(UI.textPrimary)
                .lineLimit(1)
                .frame(width: 72, alignment: .trailing)

            HStack(spacing: 6) {
                if let dir = proc.workingDirectory, dir.path != "/" {
                    ActionIconButton(
                        id: "dev.proc.reveal.\(String(proc.pid))",
                        symbol: "folder",
                        label: "Reveal working folder in Finder"
                    ) {
                        NSWorkspace.shared.activateFileViewerSelecting([dir])
                    }
                } else {
                    Color.clear.frame(width: 26, height: 26).accessibilityHidden(true)
                }

                Button("Quit") {
                    service.terminateOrphanProcess(proc, force: false)
                }
                .buttonStyle(PanelButtonStyle())
                .actionTooltip("Send quit signal to \(proc.name) (PID \(String(proc.pid)))")

                ActionIconButton(
                    id: "dev.proc.force.\(String(proc.pid))",
                    symbol: "bolt.slash",
                    label: "Force quit \(proc.name)",
                    tint: UI.stateError,
                    isDestructive: true
                ) {
                    devProcToForceQuit = proc
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(isAlternate ? UI.surfaceRaised.opacity(0.15) : Color.clear)
    }

    private func devProcessMeta(_ proc: DevProcessInfo, showRuntime: Bool, showPID: Bool) -> some View {
        HStack(spacing: 6) {
            if showRuntime {
                BadgePill(proc.runtime, isAccent: true)
            }

            if proc.isOrphaned {
                Text("Orphaned")
                    .font(UI.captionFont)
                    .foregroundStyle(adaptiveAmber)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Capsule(style: .continuous).fill(adaptiveAmber.opacity(0.14)))
            }

            if showPID {
                Text("PID \(String(proc.pid))")
                    .font(UI.monoFont.monospacedDigit())
                    .foregroundStyle(UI.textTertiary)
            }
        }
        .lineLimit(1)
        .fixedSize()
    }

    // MARK: - Quick Jump Strip

    private var quickJumpStrip: some View {
        SectionCard(title: "Related developer tools", symbol: "arrow.up.right.square") {
            AdaptiveCardGrid(minimumColumnWidth: 210, maximumColumns: 3, spacing: UI.spaceMD) {
                quickJumpTile(
                    section: .disk,
                    subtitle: "Developer caches, build artifacts, and SSD health"
                )
                quickJumpTile(
                    section: .cleaner,
                    subtitle: "Manage installed apps and leftover files"
                )
                quickJumpTile(
                    section: .redact,
                    subtitle: "Hide API keys from Claude Code and Codex"
                )
            }
        }
    }

    private func quickJumpTile(section: MainSection, subtitle: String) -> some View {
        Button {
            windowModel.selection = section
        } label: {
            HStack(spacing: 10) {
                ModuleSquircleBadge(symbol: section.symbolName, color: section.accent, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(section.title)
                            .font(UI.cardTitleFont)
                            .foregroundStyle(UI.textPrimary)
                        Spacer(minLength: 0)
                        HStack(spacing: 2) {
                            Text("Open")
                            Image(systemName: "arrow.up.right")
                        }
                        .font(UI.captionFont)
                            .foregroundStyle(section.accent ?? UI.textSecondary)
                    }
                    Text(subtitle)
                        .font(UI.captionFont)
                        .foregroundStyle(UI.textSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .insetWell()
        }
        .buttonStyle(ScalePressButtonStyle())
        .actionTooltip("Open \(section.title)")
    }

    private var adaptiveAmber: Color {
        colorScheme == .dark
            ? Color(red: 0.941, green: 0.706, blue: 0.235)
            : Color(red: 0.565, green: 0.333, blue: 0.0)
    }
}
