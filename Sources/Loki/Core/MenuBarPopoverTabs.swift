import AppKit
import SwiftUI

// MARK: - Popover Tab Switcher

struct PopoverTabRail: View {
    @Binding var selection: SystemStatsPopoverTab
    let portsCount: Int
    let orphansCount: Int
    let agentsCount: Int

    var body: some View {
        NativePopoverTabRail(
            selection: $selection,
            names: Dictionary(uniqueKeysWithValues: SystemStatsPopoverTab.allCases.map { ($0, name(for: $0)) }),
            showsDevAttention: orphansCount > 0
        )
        .frame(width: 52)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(UI.sidebarBackground)
    }

    private func name(for tab: SystemStatsPopoverTab) -> String {
        switch tab {
        case .ports where portsCount > 0: return "Ports · \(portsCount) listening"
        case .dev where orphansCount > 0: return "Dev Monitor · \(orphansCount) orphaned"
        case .dev where agentsCount > 0: return "Dev Monitor · \(agentsCount) active"
        default: return tab.title
        }
    }
}

private struct NativePopoverTabRail: NSViewRepresentable {
    @Binding var selection: SystemStatsPopoverTab
    let names: [SystemStatsPopoverTab: String]
    let showsDevAttention: Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 8, bottom: 0, right: 8)
        stack.setAccessibilityLabel("Menu bar views")

        for tab in SystemStatsPopoverTab.allCases {
            if tab == .ports {
                let separator = NSBox()
                separator.boxType = .separator
                separator.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    separator.widthAnchor.constraint(equalToConstant: 24),
                    separator.heightAnchor.constraint(equalToConstant: 1)
                ])
                stack.addArrangedSubview(separator)
                stack.setCustomSpacing(9, after: separator)
            }
            let button = NativePopoverTabButton(tab: tab)
            button.target = context.coordinator
            button.action = #selector(Coordinator.activate(_:))
            button.onArrow = { [weak coordinator = context.coordinator] tab, forward in
                coordinator?.move(from: tab, forward: forward)
            }
            stack.addArrangedSubview(button)
            context.coordinator.buttons[tab] = button
        }
        context.coordinator.installFocusObserver()
        return stack
    }

    func updateNSView(_ stack: NSStackView, context: Context) {
        context.coordinator.parent = self
        for tab in SystemStatsPopoverTab.allCases {
            context.coordinator.buttons[tab]?.update(
                selected: selection == tab,
                name: names[tab] ?? tab.title,
                showsAttention: tab == .dev && showsDevAttention
            )
        }
    }

    static func dismantleNSView(_ stack: NSStackView, coordinator: Coordinator) {
        coordinator.removeFocusObserver()
    }

    @MainActor final class Coordinator: NSObject {
        var parent: NativePopoverTabRail
        var buttons: [SystemStatsPopoverTab: NativePopoverTabButton] = [:]
        private var focusObserver: NSObjectProtocol?

        init(_ parent: NativePopoverTabRail) { self.parent = parent }

        @objc func activate(_ sender: NativePopoverTabButton) {
            select(sender.tab, focus: sender)
        }

        func move(from tab: SystemStatsPopoverTab, forward: Bool) {
            let tabs = SystemStatsPopoverTab.allCases
            guard let index = tabs.firstIndex(of: tab) else { return }
            let next = tabs[(index + (forward ? 1 : tabs.count - 1)) % tabs.count]
            guard let button = buttons[next] else { return }
            select(next, focus: button)
        }

        private func select(_ tab: SystemStatsPopoverTab, focus button: NativePopoverTabButton) {
            parent.selection = tab
            buttons.values.forEach {
                $0.update(
                    selected: $0.tab == tab,
                    name: parent.names[$0.tab] ?? $0.tab.title,
                    showsAttention: $0.tab == .dev && parent.showsDevAttention
                )
            }
            button.window?.makeFirstResponder(button)
        }

        func installFocusObserver() {
            focusObserver = NotificationCenter.default.addObserver(
                forName: MenuBarCommandCenterController.focusRailNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let button = self.buttons[self.parent.selection] else { return }
                    button.window?.makeFirstResponder(button)
                }
            }
        }

        func removeFocusObserver() {
            if let focusObserver { NotificationCenter.default.removeObserver(focusObserver) }
            focusObserver = nil
        }
    }
}

private final class NativePopoverTabButton: NSButton {
    let tab: SystemStatsPopoverTab
    var onArrow: ((SystemStatsPopoverTab, Bool) -> Void)?
    private var selectedTab = false
    private var hovering = false
    private var tracking: NSTrackingArea?
    private var lastName: String?
    private var symbolInitialized = false
    private let focusCue = CALayer()
    private let attentionDot = CALayer()

    init(tab: SystemStatsPopoverTab) {
        self.tab = tab
        super.init(frame: NSRect(x: 0, y: 0, width: 36, height: 36))
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 36), heightAnchor.constraint(equalToConstant: 36)
        ])
        isBordered = false
        bezelStyle = .regularSquare
        imagePosition = .imageOnly
        focusRingType = .none
        wantsLayer = true
        layer?.cornerRadius = 8
        focusCue.cornerRadius = 1
        focusCue.isHidden = true
        attentionDot.cornerRadius = 3
        attentionDot.isHidden = true
        layer?.addSublayer(focusCue)
        layer?.addSublayer(attentionDot)
        setAccessibilityRole(.radioButton)
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    override func isAccessibilityFocused() -> Bool { window?.firstResponder === self }

    func update(selected: Bool, name: String, showsAttention: Bool) {
        let selectionChanged = selectedTab != selected
        selectedTab = selected
        if lastName != name {
            lastName = name
            toolTip = name
            setAccessibilityLabel(name)
        }
        if selectionChanged || !symbolInitialized { updateSymbol() }
        setAccessibilityValue(selected)
        attentionDot.isHidden = !showsAttention
        refreshAppearance()
    }

    override func layout() {
        super.layout()
        focusCue.frame = CGRect(x: (bounds.width - 12) / 2, y: 2, width: 12, height: 2)
        attentionDot.frame = CGRect(x: bounds.width - 8, y: bounds.height - 8, width: 6, height: 6)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; refreshAppearance() }
    override func mouseExited(with event: NSEvent) { hovering = false; refreshAppearance() }
    override func becomeFirstResponder() -> Bool { let accepted = super.becomeFirstResponder(); refreshAppearance(); return accepted }
    override func resignFirstResponder() -> Bool { let accepted = super.resignFirstResponder(); refreshAppearance(); return accepted }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else {
            super.keyDown(with: event); return
        }
        switch event.keyCode {
        case 125: onArrow?(tab, true)
        case 126: onArrow?(tab, false)
        case 36, 49: performClick(nil)
        default: super.keyDown(with: event)
        }
    }

    private func updateSymbol() {
        let filledName = "\(tab.symbolName).fill"
        let symbol = selectedTab
            ? NSImage(systemSymbolName: filledName, accessibilityDescription: nil)
                ?? NSImage(systemSymbolName: tab.symbolName, accessibilityDescription: nil)
            : NSImage(systemSymbolName: tab.symbolName, accessibilityDescription: nil)
        let configuration = NSImage.SymbolConfiguration(pointSize: 17, weight: selectedTab ? .semibold : .medium)
        image = symbol?.withSymbolConfiguration(configuration)
        symbolInitialized = true
    }

    private func refreshAppearance() {
        let focused = window?.firstResponder === self
        contentTintColor = selectedTab || hovering || focused ? NSColor(Pop.ink) : NSColor(Pop.dim)
        focusCue.isHidden = !focused || selectedTab
        // Layer colours are fixed when set: resolve them for this view's appearance,
        // not the system's (Loki light on a dark Mac drew the dark fill).
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor(selectedTab ? UI.navSelectedFill : hovering || focused ? UI.navHoverFill : .clear).cgColor
            focusCue.backgroundColor = NSColor(Pop.ink).cgColor
            attentionDot.backgroundColor = NSColor(Pop.attn).cgColor
        }
    }
}

// MARK: - Thermals Tab (Popover)

struct PopoverThermalsTab: View {
    private let stats = SystemStatsService.shared
    var onOpenFanSettings: (() -> Void)? = nil

    var body: some View {
        let thermal = stats.thermal
        let sensors = thermal?.sensors ?? []

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 16) {
                chipSummary(thermal)
                    .frame(width: 172, alignment: .leading)
                Divider()
                fanSummary(thermal)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Pop.tile))

            HStack(alignment: .firstTextBaseline) {
                Text("Temperatures by part")
                    .font(.system(size: 15, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if !sensors.isEmpty {
                    Text(sensors.count == 1 ? "1 sensor" : "\(sensors.count) sensors")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Pop.dim)
                }
            }
            .padding(.horizontal, 4)

            ScrollView {
                if !sensors.isEmpty {
                    ThermalSensorList(readings: sensors)
                        .padding(.horizontal, 4)
                } else {
                    HStack(spacing: 6) {
                        if thermal == nil { ProgressView().controlSize(.small) }
                        Text(thermal == nil ? "Reading temperatures…" : "This Mac doesn’t report individual sensor temperatures.")
                    }
                    .font(.callout).foregroundStyle(Pop.dim)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func chipSummary(_ thermal: ThermalTelemetry?) -> some View {
        let tint: Color = switch thermal?.level {
        case .cool: Pop.clip
        case .warm: Pop.awake
        case .hot, .throttling: UI.stateError
        case nil: Pop.dim
        }
        return VStack(alignment: .leading, spacing: 4) {
            Label("Hottest chip sensor", systemImage: "cpu")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Pop.dim)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if let peak = thermal?.socTemperatureCelsius {
                    Text(peak, format: .number.precision(.fractionLength(1)))
                        .font(.system(size: 31, weight: .semibold).monospacedDigit())
                    Text("°C").font(.system(size: 15)).foregroundStyle(Pop.dim)
                } else {
                    Text(thermal == nil ? "Reading…" : "Unavailable")
                        .font(.system(size: 18, weight: .medium))
                }
                if thermal?.socTemperatureCelsius != nil, let level = thermal?.level {
                    Text(level.title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tint)
                        .accessibilityLabel("Thermal state \(level.title)")
                        .padding(.leading, 4)
                }
            }
            if thermal?.socTemperatureCelsius == nil, let level = thermal?.level {
                Text("Thermal state · \(level.title)")
                    .font(.system(size: 11)).foregroundStyle(tint)
            } else if let average = thermal?.socAverageCelsius {
                Text("Average \(average, format: .number.precision(.fractionLength(1))) °C")
                    .font(.system(size: 11).monospacedDigit()).foregroundStyle(Pop.dim)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func fanSummary(_ thermal: ThermalTelemetry?) -> some View {
        let reported = thermal?.fans ?? []
        let fans = reported.isEmpty ? (thermal?.fanRPMs ?? []).enumerated().map {
            FanTelemetry(id: $0.offset, currentRPM: $0.element)
        } : reported
        return VStack(alignment: .leading, spacing: 6) {
            Label("Cooling mode", systemImage: "fanblades")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(Pop.dim)
            FanControlMenu(thermal: thermal, openSettings: onOpenFanSettings)
                .frame(maxWidth: .infinity, alignment: .leading)

            if !fans.isEmpty {
                let useTwoColumns = fans.count > 3
                let column = GridItem(.flexible(), spacing: 16)
                LazyVGrid(columns: Array(repeating: column, count: useTwoColumns ? 2 : 1), spacing: 6) {
                    ForEach(fans) { fan in
                        fanRow(id: fan.id, rpm: fan.currentRPM, maximum: useTwoColumns ? nil : fan.maxRPM)
                    }
                }
            } else {
                Text(thermal == nil ? "Reading fan speeds…" : "No fan speeds reported")
                    .font(.callout).foregroundStyle(Pop.dim)
            }
        }
    }

    private func fanRow(id: Int, rpm: Int, maximum: Int?) -> some View {
        HStack(spacing: 10) {
            Text("Fan \(id + 1)").fixedSize()
            if let maximum, maximum > 0 {
                ProgressView(value: Double(min(max(rpm, 0), maximum)), total: Double(maximum))
                    .progressViewStyle(.linear).tint(Pop.stats)
                    .accessibilityHidden(true)
            } else {
                Spacer(minLength: 0)
            }
            Text("\(rpm.formatted()) RPM")
                .fontWeight(.semibold).monospacedDigit()
                .frame(minWidth: 79, alignment: .trailing)
        }
        .font(.system(size: 13))
        .frame(minHeight: 20)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Ports & Orphans Tab (Popover)

struct PopoverPortsTab: View {
    @Bindable private var stats = SystemStatsService.shared
    @State private var query: String = ""
    @State private var copiedPortId: String? = nil
    @State private var showingOrphans = false

    private var filteredPorts: [ListeningPortInfo] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return stats.listeningPorts }
        return stats.listeningPorts.filter { info in
            String(info.port).contains(q)
                || info.processName.lowercased().contains(q)
                || (info.frameworkHint?.lowercased().contains(q) ?? false)
                || (info.parentProcessName?.lowercased().contains(q) ?? false)
                || info.bindAddress.lowercased().contains(q)
        }
    }

    private var filteredOrphans: [DevProcessInfo] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return stats.orphanedProcesses }
        return stats.orphanedProcesses.filter { proc in
            proc.name.lowercased().contains(q)
                || proc.runtime.lowercased().contains(q)
                || proc.commandHint.lowercased().contains(q)
                || String(proc.pid).contains(q)
        }
    }

    var body: some View {
        let ports = filteredPorts
        let orphans = filteredOrphans
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 2) {
                    scopeButton("Listening", count: ports.count, orphaned: false)
                    scopeButton("Orphaned", count: orphans.count, orphaned: true)
                }
                MonitorFilterBar(query: $query, placeholder: "Filter ports or processes", refreshHelp: "Refresh ports and orphaned processes")
            }

            if showingOrphans {
                HStack {
                    Text("Orphaned processes").font(.headline)
                    Spacer()
                    OrphanCleanupButton()
                }
                .padding(.horizontal, 8)
                if orphans.isEmpty {
                    if stats.hasScannedOrphans {
                        monitorEmpty(stats.orphanedProcesses.isEmpty ? "No orphaned processes" : "No matching processes")
                    } else {
                        monitorEmpty("Scanning orphaned processes…")
                    }
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(orphans) { process in
                                MonitorProcessRow(process: process)
                                Divider()
                            }
                        }.padding(.horizontal, 8)
                    }
                }
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Text("Port").frame(width: 52, alignment: .leading)
                        Text("Process").frame(maxWidth: .infinity, alignment: .leading)
                        Text("Listening on").frame(width: 102, alignment: .leading)
                        Color.clear.frame(width: 78, height: 1)
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Pop.dim)
                    .padding(.horizontal, 10).frame(height: 27)
                    .background(Pop.tile)
                    .accessibilityHidden(true)
                    if !stats.hasScannedPorts && stats.listeningPorts.isEmpty {
                        ProgressView("Scanning local ports…").controlSize(.small)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if ports.isEmpty {
                        monitorEmpty(stats.listeningPorts.isEmpty ? "No listening TCP ports" : "No matching ports")
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(ports) { port in
                                    portRow(port)
                                    Divider()
                                }
                            }
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 7))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func scopeButton(_ title: String, count: Int, orphaned: Bool) -> some View {
        let selected = showingOrphans == orphaned
        return Button { showingOrphans = orphaned } label: {
            HStack(spacing: 5) {
                Text(title).fontWeight(selected ? .semibold : .regular)
                Text(count.formatted()).monospacedDigit().foregroundStyle(Pop.dim)
            }
            .font(.system(size: 12))
            .padding(.horizontal, 9).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 6).fill(selected ? UI.navSelectedFill : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(PopPressStyle())
        .actionTooltip(orphaned ? "Show orphaned processes" : "Show listening ports")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func portRow(_ info: ListeningPortInfo) -> some View {
        HStack(spacing: 8) {
            Text(":\(String(info.port))")
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(Pop.stats)
                .frame(width: 52, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(info.processName).font(.system(size: 12, weight: .medium))
                let metadata = [
                    info.frameworkHint, info.parentProcessName,
                    info.workingDirectory.flatMap { $0.path == "/" ? nil : $0.lastPathComponent }
                ].compactMap { $0 }.joined(separator: " · ")
                if !metadata.isEmpty { Text(metadata).font(.system(size: 10.5)).foregroundStyle(Pop.dim) }
            }
            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(info.bindAddress).font(.system(size: 11, design: .monospaced))
                    .lineLimit(1).truncationMode(.middle)
                if info.isExposedToLAN {
                    Text("LAN").font(.system(size: 10, weight: .medium)).foregroundStyle(Pop.awake)
                }
            }
            .frame(width: 102, alignment: .leading)
            .help(info.bindAddress)
            HStack(spacing: 0) {
                if let url = URL(string: info.urlString), info.urlString.hasPrefix("http") {
                    ActionIconButton(id: "menu-port-open-\(info.id)", symbol: "safari", label: "Open \(info.urlString)") {
                        NSWorkspace.shared.open(url)
                    }
                }
                ActionIconButton(id: "menu-port-copy-\(info.id)", symbol: copiedPortId == info.id ? "checkmark" : "doc.on.doc",
                                 label: "Copy \(info.urlString)", tint: copiedPortId == info.id ? Pop.clip : Pop.dim) {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(info.urlString, forType: .string)
                    copiedPortId = info.id
                }
                if info.pid != ProcessInfo.processInfo.processIdentifier {
                    ActionIconButton(id: "menu-port-stop-\(info.id)", symbol: "stop.circle", label: "Stop \(info.processName) (PID \(String(info.pid)))",
                                     isDestructive: true) { stats.terminatePortOwner(info, force: false) }
                }
            }
            .frame(width: 78, alignment: .leading)
        }
        .frame(minHeight: 34).padding(.horizontal, 10)
    }
}

// MARK: - Dev Tab (Popover)

struct PopoverDevTab: View {
    @Bindable private var stats = SystemStatsService.shared
    @State private var query: String = ""

    private var filteredAgents: [AgentSessionInfo] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return stats.activeAgents }
        return stats.activeAgents.filter { agent in
            agent.agentName.lowercased().contains(q)
                || agent.state.title.lowercased().contains(q)
                || (agent.projectDirectory?.lastPathComponent.lowercased().contains(q) ?? false)
                || String(agent.pid).contains(q)
        }
    }

    private var filteredDevProcesses: [DevProcessInfo] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = stats.devProcesses.sorted { a, b in
            if a.isOrphaned != b.isOrphaned { return a.isOrphaned && !b.isOrphaned }
            return a.physFootprintBytes > b.physFootprintBytes
        }
        guard !q.isEmpty else { return base }
        return base.filter { proc in
            proc.name.lowercased().contains(q)
                || proc.runtime.lowercased().contains(q)
                || proc.commandHint.lowercased().contains(q)
                || String(proc.pid).contains(q)
        }
    }

    var body: some View {
        let agents = filteredAgents
        let processes = filteredDevProcesses
        VStack(spacing: 10) {
            MonitorFilterBar(query: $query, placeholder: "Filter agents, runtimes, or PIDs", refreshHelp: "Refresh AI agents and dev processes")

            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    monitorHeading("Agent sessions", count: agents.count)
                    if !stats.hasScannedAgents && stats.activeAgents.isEmpty {
                        ProgressView("Scanning sessions…").controlSize(.small)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if agents.isEmpty {
                        monitorEmpty(stats.activeAgents.isEmpty ? "No active agent sessions" : "No matching sessions")
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(agents) { agent in
                                    agentRow(agent)
                                    Divider()
                                }
                            }
                        }
                    }
                }
                .padding(10)
                .frame(width: 243)
                .frame(maxHeight: .infinity, alignment: .topLeading)
                .background(RoundedRectangle(cornerRadius: 9).fill(Pop.tile))

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        monitorHeading("Runtimes", count: processes.count)
                        Spacer(minLength: 3)
                        OrphanCleanupButton()
                    }
                    if processes.isEmpty {
                        if stats.hasScannedOrphans {
                            monitorEmpty(stats.devProcesses.isEmpty ? "No dev runtimes running" : "No matching runtimes")
                        } else {
                            monitorEmpty("Scanning runtimes…")
                        }
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(processes) { process in
                                    MonitorProcessRow(process: process)
                                    Divider()
                                }
                            }
                        }
                    }
                }
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    private func agentRow(_ agent: AgentSessionInfo) -> some View {
        let stateColor: Color = switch agent.state {
        case .working: Pop.clip
        case .needsInput: Pop.awake
        case .idle: Pop.dim
        }
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 2) {
                Text(agent.agentName).font(.system(size: 13, weight: .semibold)).foregroundStyle(Pop.ink).lineLimit(1)
                Spacer(minLength: 2)
                if let folder = agent.projectDirectory, folder.path != "/" {
                    ActionIconButton(id: "menu-agent-folder-\(agent.pid)", symbol: "folder", label: "Reveal \(folder.path) in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([folder])
                    }
                }
                if agent.pid != ProcessInfo.processInfo.processIdentifier {
                    ActionIconButton(id: "menu-agent-stop-\(agent.pid)", symbol: "stop.circle",
                                     label: "Stop \(agent.agentName) (PID \(String(agent.pid)))", isDestructive: true) {
                        stats.terminateAgentProcess(agent, force: false)
                    }
                }
            }
            HStack(spacing: 5) {
                Circle().fill(stateColor).frame(width: 6, height: 6).accessibilityHidden(true)
                Text(agent.state.title).foregroundStyle(stateColor).fixedSize()
                if let folder = agent.projectDirectory, folder.path != "/" {
                    Text(folder.lastPathComponent).lineLimit(1).truncationMode(.middle)
                }
            }
            let detail = [
                SystemStatsFormatting.formatBytes(agent.physFootprintBytes),
                "Up \(SystemStatsFormatting.formatUptime(agent.uptimeSeconds))",
                agent.childProcessCount > 0 ? "\(String(agent.childProcessCount)) children" : nil
            ].compactMap { $0 }.joined(separator: " · ")
            Text(detail).monospacedDigit().fixedSize(horizontal: false, vertical: true)
            if !agent.listeningPorts.isEmpty {
                Text(agent.listeningPorts.prefix(2).map { ":\(String($0))" }.joined(separator: "  "))
                    .foregroundStyle(Pop.stats).monospaced()
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(Pop.dim)
        .padding(.vertical, 6)
    }
}

// The process tools share the same filter, refresh state and orphan actions.
private struct MonitorFilterBar: View {
    @Binding var query: String
    let placeholder: String
    let refreshHelp: String
    private let stats = SystemStatsService.shared

    var body: some View {
        HStack(spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Pop.dim).accessibilityHidden(true)
                TextField(placeholder, text: $query)
                    .textFieldStyle(.plain).accessibilityLabel(placeholder)
                if !query.isEmpty {
                    ActionIconButton(id: "menu-clear-\(refreshHelp)", symbol: "xmark.circle.fill", label: "Clear filter") { query = "" }
                }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 8).frame(height: 29)
            .background(RoundedRectangle(cornerRadius: 7).fill(Pop.tile))
            ActionIconButton(id: "menu-refresh-\(refreshHelp)", symbol: "arrow.clockwise", label: refreshHelp,
                             isLoading: stats.isRefreshingExtended) { stats.refreshExtendedTelemetryNow() }
        }
    }
}

@MainActor private func monitorHeading(_ title: String, count: Int) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 5) {
        Text(title).font(.system(size: 14, weight: .semibold))
        Text(count.formatted()).font(.system(size: 12).monospacedDigit()).foregroundStyle(Pop.dim)
    }
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isHeader)
}

@MainActor private func monitorEmpty(_ message: String) -> some View {
    Text(message).font(.system(size: 12)).foregroundStyle(Pop.dim)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
}

private struct OrphanCleanupButton: View {
    private let stats = SystemStatsService.shared
    @State private var confirming = false

    var body: some View {
        let count = stats.orphanedProcesses.count
        if count > 0 {
            HStack(spacing: 6) {
                if confirming {
                    Button("Stop \(count.formatted())?") {
                        confirming = false
                        stats.cleanAllOrphanProcesses(force: false)
                    }
                    .foregroundStyle(UI.stateError)
                    .actionTooltip("Confirm stopping all \(count.formatted()) orphaned processes")
                    Button("Cancel") { confirming = false }
                        .actionTooltip("Cancel stopping orphaned processes")
                } else {
                    Button("Stop orphans…") { confirming = true }
                        .foregroundStyle(Pop.attn)
                        .actionTooltip("Stop all \(count.formatted()) orphaned processes")
                }
            }
            .fixedSize()
            .font(.system(size: 11, weight: .medium))
            .buttonStyle(PopPressStyle())
        }
    }
}

private struct MonitorProcessRow: View {
    let process: DevProcessInfo

    var body: some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(process.name)
                        .font(.system(size: 12, weight: .medium))
                    if process.isOrphaned {
                        Text("Orphaned").font(.system(size: 10, weight: .medium)).foregroundStyle(Pop.awake)
                    }
                }
                let detail = [
                    process.runtime, "PID \(String(process.pid))", "Up \(SystemStatsFormatting.formatUptime(process.uptimeSeconds))",
                    process.workingDirectory.flatMap { $0.path == "/" ? nil : $0.lastPathComponent }
                ].compactMap { $0 }.joined(separator: " · ")
                Text(detail).font(.system(size: 10.5).monospacedDigit()).foregroundStyle(Pop.dim).help(detail)
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            Text(SystemStatsFormatting.formatBytes(process.physFootprintBytes))
                .font(.system(size: 11, weight: .medium).monospacedDigit()).fixedSize()
            ActionIconButton(id: "menu-process-stop-\(process.pid)", symbol: "stop.circle",
                             label: "Stop \(process.name) (PID \(String(process.pid)))", isDestructive: true) {
                SystemStatsService.shared.terminateOrphanProcess(process, force: false)
            }
        }
        .frame(minHeight: 38)
    }
}
