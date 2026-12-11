import AppKit
import SwiftUI

public struct CaffeinateView: View {
    @Bindable private var caffeinate = CaffeinateService.shared
    @Bindable private var shortcuts = ShortcutStore.shared
    private let windowModel = MainWindowModel.shared
    @State private var sleepBlockerOwners: [SleepBlocker.Owner]?
    @State private var blockersCheckedAt: Date?
    @State private var scheduleType: ScheduleType = .duration
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum ScheduleType: String, Identifiable, CaseIterable {
        case duration = "Duration"
        case time = "At a time"
        case application = "App quits"
        var id: Self { self }
    }

    public init() {}

    private struct Floor: Identifiable {
        let value: Int
        var id: Int { value }
        var title: String { value == 0 ? "Off" : "\(value)%" }
    }

    public var body: some View {
        DetailPageScaffold(
            title: "Keep Awake",
            subtitle: "Keep your Mac awake while you need it.",
            tint: UI.caffeinateAccent,
            trailing: {
                ModuleSwitch("Keep awake", isOn: Binding(
                    get: { caffeinate.isActive },
                    set: { caffeinate.setActive($0) }
                ))
            }
        ) {
            sessionCard
            OverviewColumns {
                durationCard
            } secondary: {
                rulesCard
            }
            sleepBlockersCard
            stayAwakeCard
            advancedCard
        }
        .onChange(of: windowModel.isWindowVisible, initial: true) { _, visible in
            if visible { refreshSleepBlockers() }
        }
        .onAppear {
            if blockersCheckedAt == nil { refreshSleepBlockers() }
        }
        .onChange(of: caffeinate.isActive) { _, _ in
            if windowModel.isWindowVisible { refreshSleepBlockers() }
        }
    }

    private var sessionCard: some View {
        let timedSession = caffeinate.session?.endDate
        let waitingToStart = !caffeinate.isActive
        let figure = if timedSession != nil, caffeinate.isActive {
            CaffeinateService.formatCompact(caffeinate.remainingSeconds)
        } else if waitingToStart {
            caffeinate.timerEnabled ? KeepAwakeText.length(caffeinate.timerDuration) : "Until stopped"
        } else {
            caffeinate.tileText
        }
        return OverviewColumns(primaryFraction: 0.47) {
            HStack(alignment: .center, spacing: 15) {
                CoffeeCup(service: caffeinate, tint: UI.caffeinateAccent, size: 58)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(waitingToStart ? "Next session" : timedSession == nil ? "Keeping your Mac awake" : "Time remaining")
                        .font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
                    Text(figure).font(UI.leadFont.monospacedDigit()).foregroundStyle(UI.textPrimary)
                        .contentTransition(.numericText())
                        .animation(reduceMotion ? nil : UI.Motion.quick, value: figure)
                }
                Spacer(minLength: 4)
            }
            if caffeinate.isActive, let session = caffeinate.session, let end = session.endDate {
                ProgressView(value: min(1, max(0, caffeinate.remainingSeconds / max(1, end.timeIntervalSince(session.startedAt)))))
                    .tint(UI.caffeinateAccent).accessibilityLabel("Session time remaining")
                Text("Ends at \(end.formatted(date: .omitted, time: .shortened))")
                    .font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
            } else if waitingToStart, caffeinate.lastStop != nil || caffeinate.skippingRule != nil {
                Text(caffeinate.tileText).font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
            }
            HStack(spacing: UI.spaceSM) {
                Button(caffeinate.isActive ? "Stop session" : "Start session") { caffeinate.toggle() }
                    .buttonStyle(PanelButtonStyle(isPrimary: !caffeinate.isActive))
                    .actionTooltip(caffeinate.isActive ? "Allow your Mac to sleep" : "Start with the displayed duration")
                if let combo = shortcuts.activeCombo(.keepAwake) {
                    Keycap(combo.display).help("Turn Keep Awake on or off from any app")
                }
            }
        } secondary: {
            Text(caffeinate.isActive ? "Change duration" : "Start for a duration").font(UI.cardTitleFont)
            ViewThatFits(in: .horizontal) {
                presetPills(CaffeinatePreset.all)
                VStack(alignment: .leading, spacing: UI.spaceSM) {
                    presetPills(Array(CaffeinatePreset.all.prefix(4)))
                    presetPills(Array(CaffeinatePreset.all.dropFirst(4)))
                }
            }
        }
        .moduleLead()
    }

    private func presetPills(_ presets: [CaffeinatePreset]) -> some View {
        ChoicePills(presets, title: \.shortTitle,
                    isSelected: { lengthSelected($0.seconds) },
                    select: { caffeinate.selectPreset($0.seconds, activateImmediately: true) },
                    tooltip: { $0.seconds == nil ? "Keep awake until you turn it off" : "Keep awake for \($0.title)" },
                    accessibilityTitle: \.title)
    }

    private var durationCard: some View {
        ModuleSection("Schedule a session", symbol: "calendar.badge.clock") {
            PageTabs(label: "Session end condition", items: ScheduleType.allCases, selection: $scheduleType, title: \.rawValue)
            VStack(alignment: .leading, spacing: UI.spaceMD) {
                switch scheduleType {
                case .duration:
                    HStack(spacing: UI.spaceMD) {
                        Stepper(KeepAwakeText.length(Double(caffeinate.customMinutes) * 60),
                                value: $caffeinate.customMinutes, in: 15...(24 * 60), step: 15)
                            .font(UI.cardTitleFont.monospacedDigit())
                            .actionTooltip("Adjust session length in 15-minute steps")
                        Button("Start timed session") {
                            caffeinate.start(.at(Date().addingTimeInterval(Double(caffeinate.customMinutes) * 60), showsClock: false))
                        }
                        .buttonStyle(PanelButtonStyle())
                        .actionTooltip("Start Keep Awake for the selected duration")
                    }
                case .time:
                    DatePicker("End at", selection: $caffeinate.untilTime, displayedComponents: .hourAndMinute)
                        .actionTooltip("Choose the time your Mac can sleep")
                    Button("Start until this time") { startUntil() }
                        .buttonStyle(PanelButtonStyle())
                        .actionTooltip("Keep Mac awake until the chosen time")
                case .application:
                    Text("Keep awake while an app is running").font(UI.bodyFont)
                    LokiDropdownPill(runningAppTitle) {
                        ForEach(KeepAwakeMenu.runningApps(), id: \.processIdentifier) { app in
                            Button(app.localizedName ?? app.bundleIdentifier ?? "") {
                                if let id = app.bundleIdentifier {
                                    caffeinate.start(.whenAppQuits(bundleID: id, name: app.localizedName ?? id))
                                }
                            }
                        }
                    }
                    .actionTooltip("Start a session that ends when the chosen app quits")
                }
            }
            .padding(UI.spaceMD)
            .frame(maxWidth: .infinity, alignment: .leading)
            .tileSurface()
        }
    }

    private var stayAwakeCard: some View {
        ModuleDisclosure("Display and sleep safeguards", symbol: "shield.lefthalf.filled",
                         summary: caffeinate.preventDisplaySleep ? "Display stays on" : "Display can sleep") {
            VStack(alignment: .leading, spacing: UI.rowSpacing) {
                IconRow(
                    icon: "display",
                    label: "Keep display on",
                    info: "When off, the display may sleep and lock while background tasks keep running."
                ) {
                    ModuleSwitch("Keep display on", isOn: $caffeinate.preventDisplaySleep)
                }
                PanelDivider(inset: UI.rowLabelInset)
                IconRow(
                    icon: "laptopcomputer",
                    label: "Keep awake when lid is closed",
                    info: "Keeps background tasks and AI agents running with the lid closed. Stops automatically if the Mac runs hot or hits your battery limit."
                ) {
                    ModuleSwitch("Keep awake when lid is closed", isOn: $caffeinate.preventLidCloseSleep)
                }
                hint(caffeinate.preventLidCloseSleep
                     ? "Closed-lid sleep is disabled during a session."
                     : "With the lid closed, your Mac normally sleeps unless an external display and power are connected.")
                if caffeinate.hasBattery {
                    PanelDivider(inset: UI.rowLabelInset)
                    IconRow(icon: "battery.25percent", label: "Stop at battery") {
                        ChoicePills(CaffeinateService.batteryFloorChoices.map(Floor.init), title: \.title,
                                    isSelected: { $0.value == caffeinate.batteryFloor },
                                    select: { caffeinate.batteryFloor = $0.value },
                                    tooltip: { $0.value == 0 ? "Never stop for a low battery" : "Stop when the battery reaches \($0.title)" })
                    }
                }
                PanelDivider(inset: UI.rowLabelInset)
                IconRow(icon: "leaf.fill", label: "Stop in Low Power Mode on battery") {
                    ModuleSwitch("Stop in Low Power Mode on battery", isOn: $caffeinate.stopOnLowPowerMode)
                }
                PanelDivider(inset: UI.rowLabelInset)
                IconRow(icon: "menubar.rectangle", label: "Show cup in the menu bar") {
                    ModuleSwitch("Show cup in the menu bar", isOn: $caffeinate.showsCupInMenuBar)
                }
                PanelDivider(inset: UI.rowLabelInset)
                IconRow(icon: "command", label: "Turn Keep Awake on or off shortcut") {
                    ShortcutRecorder(action: .keepAwake)
                }
            }
        }
    }

    private var rulesCard: some View {
        ModuleSection("Automation rules", symbol: "arrow.triangle.branch") {
            VStack(alignment: .leading, spacing: UI.rowSpacing) {
                HStack {
                    Text(!caffeinate.rulesEnabled ? "Rules are off"
                         : caffeinate.rules.isEmpty ? "No rules added" : "\(caffeinate.rules.count) added")
                        .font(UI.secondaryFont.monospacedDigit())
                        .foregroundStyle(UI.textSecondary)
                    Spacer()
                    addRuleMenu
                    ModuleSwitch("Use rules", isOn: $caffeinate.rulesEnabled,
                                 tooltip: "Apply matching rules when power and temperature allow")
                }
                PanelDivider(inset: UI.rowLabelInset)
                IconRow(
                    icon: "brain.head.profile",
                    label: "While an AI agent is working",
                    info: "Detects active turns in Claude Code and Codex (not while they wait at the prompt). The display may still sleep. Shows when one is waiting on your answer or approval."
                ) {
                    if let waiting = caffeinate.waitingText {
                        AgentNeedsYouBadge(text: waiting)
                    } else if caffeinate.rules.contains(.agentsWorking) {
                        Text(ruleStatus(.agentsWorking)).font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
                    }
                    ModuleSwitch("While an AI agent is working", isOn: Binding(
                        get: { caffeinate.rules.contains(.agentsWorking) },
                        set: { $0 ? caffeinate.addRule(.agentsWorking) : caffeinate.removeRule(.agentsWorking) }
                    ))
                }
                .task { await caffeinate.refreshWaitingAgents() }
                ForEach(caffeinate.rules.filter { $0 != .agentsWorking }) { rule in
                    PanelDivider(inset: UI.rowLabelInset)
                    ruleRow(rule)
                }
            }
        }
    }

    private var advancedCard: some View {
        ModuleDisclosure("Disk and power options", symbol: "terminal",
                         summary: caffeinate.preventDiskIdle ? "Keep disks spinning" : "Allow disk sleep") {
            VStack(alignment: .leading, spacing: UI.rowSpacing) {
                IconRow(icon: "internaldrive.fill", label: "Keep disks spinning") {
                    ModuleSwitch("Keep disks spinning", isOn: $caffeinate.preventDiskIdle)
                }
                PanelDivider(inset: UI.rowLabelInset)
                IconRow(icon: "bolt.fill", label: "No system sleep on the power adapter") {
                    ModuleSwitch("No system sleep on the power adapter", isOn: $caffeinate.preventSystemSleep)
                }
                PanelDivider(inset: UI.rowLabelInset)
                IconRow(icon: "terminal", label: "Terminal equivalent") {
                    Text(cliEquivalentCommand)
                        .font(UI.monoFont)
                        .foregroundStyle(UI.textSecondary)
                        .textSelection(.enabled)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .insetWell(cornerRadius: UI.keycapRadius)
                }
            }
        }
    }

    private var sleepBlockersCard: some View {
        ModuleSection("What’s blocking sleep?", symbol: "moon.zzz") {
            VStack(alignment: .leading, spacing: UI.rowSpacing) {
                if let sleepBlockerOwners {
                    if sleepBlockerOwners.isEmpty {
                        sleepBlockerNote("macOS reported no active requests to stay awake at the last check.")
                    } else {
                        ForEach(sleepBlockerOwners) { owner in
                            if owner.id != sleepBlockerOwners.first?.id { PanelDivider() }
                            sleepBlockerRow(owner)
                        }
                        PanelDivider()
                        ModuleDisclosure("Technical details from macOS", symbol: "terminal",
                                         summary: "\(sleepBlockerOwners.reduce(0) { $0 + $1.requests.count }) requests") {
                            VStack(alignment: .leading, spacing: UI.spaceSM) {
                                ForEach(sleepBlockerOwners) { owner in
                                    ForEach(owner.requests) { request in
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("\(request.owner) · PID \(request.pid) · \(request.kind.rawValue)")
                                                .font(UI.secondaryFont)
                                            if let reason = request.reason {
                                                sleepBlockerNote(reason).textSelection(.enabled)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                } else if blockersCheckedAt != nil {
                    sleepBlockerNote("Couldn’t read sleep requests from macOS. Choose Check again to retry.")
                } else {
                    LoadingRow("Reading sleep requests…")
                }
                HStack {
                    if let blockersCheckedAt {
                        Text("Last checked \(blockersCheckedAt.formatted(date: .omitted, time: .shortened))")
                            .font(UI.captionFont.monospacedDigit())
                            .foregroundStyle(UI.textSecondary)
                    }
                    Spacer()
                    Button("Check again", action: refreshSleepBlockers)
                        .buttonStyle(PanelButtonStyle())
                        .actionTooltip("Check which apps are keeping the Mac or screen awake")
                }
            }
        }
    }

    private func sleepBlockerRow(_ owner: SleepBlocker.Owner) -> some View {
        HStack(alignment: .top, spacing: UI.rowSpacing) {
            Group {
                if let icon = owner.icon {
                    Image(nsImage: icon).resizable().scaledToFit()
                } else {
                    Image(systemName: owner.fallbackSymbol)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(UI.textSecondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .insetWell()
                }
            }
            .frame(width: 32, height: 32)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(owner.name).font(UI.cardTitleFont)
                ForEach(SleepBlocker.Kind.allCases.filter { kind in owner.requests.contains { $0.kind == kind } },
                        id: \.self) { kind in
                    Text(kind.effect).font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
                }
                ForEach(Set(owner.requests.compactMap(\.activity)).sorted(), id: \.self) { activity in
                    Text(activity)
                        .font(UI.secondaryFont)
                        .foregroundStyle(UI.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if owner.requests.contains(where: { $0.activity == nil }) {
                    sleepBlockerNote("No specific activity was reported for this request.")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    private func sleepBlockerNote(_ text: String) -> some View {
        Text(text)
            .font(UI.secondaryFont)
            .foregroundStyle(UI.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func refreshSleepBlockers() {
        sleepBlockerOwners = SleepBlocker.readOwners()
        blockersCheckedAt = Date()
    }

    /// While on: the running session's length. While off: the switch's default.
    private func lengthSelected(_ seconds: TimeInterval?) -> Bool {
        caffeinate.session == nil ? caffeinate.isPresetSelected(seconds) : KeepAwakeMenu.isRunning(seconds, in: caffeinate.session)
    }

    private var runningAppTitle: String {
        if case .whenAppQuits(_, let name)? = caffeinate.session?.end { return name }
        return "Choose app"
    }

    private func startUntil() {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: caffeinate.untilTime)
        guard let date = KeepAwakePolicy.untilDate(hour: parts.hour ?? 0, minute: parts.minute ?? 0, now: Date()) else { return }
        caffeinate.start(.at(date, showsClock: true))
    }

    private var addRuleMenu: some View {
        LokiDropdownPill("Add rule") {
            Button {
                pickApp { .appRunning(bundleID: $0, name: $1) }
            } label: {
                Label("When an app is running…", systemImage: "macwindow")
            }
            Button {
                pickApp { .appInFront(bundleID: $0, name: $1) }
            } label: {
                Label("When an app is in front…", systemImage: "macwindow.on.rectangle")
            }
            Button {
                caffeinate.addRule(.externalDisplay)
            } label: {
                Label("When an external display is connected", systemImage: "display.2")
            }
            .disabled(caffeinate.rules.contains(.externalDisplay))
            if caffeinate.hasBattery {
                Button {
                    caffeinate.addRule(.powerAdapter)
                } label: {
                    Label("When on the power adapter", systemImage: "powerplug.fill")
                }
                .disabled(caffeinate.rules.contains(.powerAdapter))
            }
        }
        .actionTooltip("Add an automatic Keep Awake rule")
    }

    private func ruleStatus(_ rule: KeepAwakeRule) -> String {
        if !caffeinate.rulesEnabled { return "Off" }
        if caffeinate.holder == .rule(rule) {
            return rule == .agentsWorking ? KeepAwakeText.agentWords(caffeinate.signals.workingAgents) : "Keeping awake"
        }
        if caffeinate.skipped.contains(rule) { return "Skipped until it stops" }
        return KeepAwakeRules.holds(rule, signals: caffeinate.signals) ? "Condition met" : "Waiting"
    }

    private func ruleRow(_ rule: KeepAwakeRule) -> some View {
        HStack(spacing: UI.rowSpacing) {
            switch rule {
            case .appRunning(let id, _), .appInFront(let id, _):
                AppIcon(bundleID: id)
            case .externalDisplay:
                Image(systemName: "display.2")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(UI.caffeinateAccent)
                    .frame(width: 18, alignment: .center)
            case .powerAdapter:
                Image(systemName: "powerplug.fill")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(UI.caffeinateAccent)
                    .frame(width: 18, alignment: .center)
            case .agentsWorking:
                Image(systemName: "brain.head.profile")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(UI.caffeinateAccent)
                    .frame(width: 18, alignment: .center)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(KeepAwakeText.ruleTitle(rule)).font(UI.bodyFont).foregroundStyle(UI.textPrimary)
                Text(ruleStatus(rule)).font(UI.secondaryFont)
                    .foregroundStyle(caffeinate.holder == .rule(rule) ? UI.caffeinateAccent : UI.textSecondary)
            }
            Spacer()
            let ruleTitle = KeepAwakeText.ruleTitle(rule)
            InlineConfirmDeleteButton(
                id: "keepawake.rule.\(rule.id)",
                symbol: "xmark",
                tooltip: "Remove rule",
                confirmLabel: "Remove",
                confirmTooltip: "Remove \(ruleTitle)"
            ) {
                caffeinate.removeRule(rule)
            }
        }
        .padding(.leading, 30)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(UI.secondaryFont)
            .foregroundStyle(UI.textSecondary)
            .padding(.leading, 30)
    }

    private func pickApp(_ rule: (String, String) -> KeepAwakeRule) {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.prompt = "Add rule"
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else { return }
        caffeinate.addRule(rule(id, FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")))
    }

    private var cliEquivalentCommand: String {
        var flags = "i"
        if caffeinate.preventDisplaySleep { flags.append("d") }
        if caffeinate.preventDiskIdle { flags.append("m") }
        if caffeinate.preventSystemSleep { flags.append("s") }
        let base = "caffeinate -\(flags)"
        let timed = (caffeinate.timerEnabled && caffeinate.timerDuration > 0)
            ? "\(base) -t \(Int(caffeinate.timerDuration.rounded()))"
            : base
        return caffeinate.preventLidCloseSleep ? "\(timed) && sudo pmset -a disablesleep 1" : timed
    }
}
