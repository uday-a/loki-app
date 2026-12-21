import AppKit
import SwiftUI

/// Writing activity, live access status, and controls for installed modules.
public struct HomeView: View {
    private var engine = EngineStatus.shared
    @Bindable private var windowModel = MainWindowModel.shared
    @Bindable private var stt = SpeechToTextService.shared
    @Bindable private var caffeinate = CaffeinateService.shared
    @Bindable private var clipboard = ClipboardService.shared
    @Bindable private var windows = WindowSnapService.shared
    @Bindable private var prompts = PromptStore.shared
    @Bindable private var redact = RedactService.shared
    @Bindable private var shortcuts = ShortcutStore.shared
    @Bindable private var history = HistoryStore.shared
    @Bindable private var appStore = AppFilterStore.shared
    @Bindable private var permissions = PermissionsModel.shared
    @Bindable private var cleaner = AppCleanerService.shared
    @Bindable private var disk = DiskAnalyzerService.shared
    @Bindable private var stats = SystemStatsService.shared

    public init() {}

    public var body: some View {
        DetailPageScaffold(
            title: "Dashboard",
            subtitle: "Local writing, voice, and everyday Mac tools.",
            symbol: MainSection.home.symbolName,
            isFullWidth: true,
            trailing: {
                HStack(spacing: UI.spaceSM) {
                    if !permissions.allRequiredGranted {
                        Button("Grant access (\(permissions.requiredGrantedCount)/\(permissions.requiredPermissionCount))…") {
                            windowModel.selection = .permissions
                        }
                        .buttonStyle(PanelButtonStyle(isPrimary: true))
                        .actionTooltip("Grant missing macOS permissions")
                    }
                }
            }
        ) {
            OverviewColumns(primaryFraction: 0.51) {
                // Same tile as the menu bar popover; on the Dashboard it sits on a card like its neighbours.
                SystemStatsTile { windowModel.selection = .stats }
                    .padding(UI.cardPadding)
                    .frame(minHeight: 202)
                    .tileSurface()
            } secondary: {
                Button { windowModel.selection = .power } label: {
                    PopoverBatteryGauge(battery: stats.powerDetails)
                        .frame(minHeight: 102)
                }
                .buttonStyle(PopPressStyle())
                .actionTooltip("Open battery and power readings")
                .accessibilityHint("Opens battery and power readings")
                KeepAwakeStatusTile { windowModel.selection = $0 }
                    .padding(.horizontal, UI.compactCardHorizontalInset)
                    .frame(height: 82)
                    .tileSurface()
            }
            OverviewColumns(primaryFraction: 0.55) {
                activityInstrumentHero
            } secondary: {
                permissionsSummary
            }
            modulesGridSection
            OverviewColumns {
                recentConversionsCard
            } secondary: {
                utilitiesGridSection
            }
        }
        .task {
            windowModel.refreshAccessibility(prompt: false)
            stt.refreshPermissionStatus()
            permissions.refresh()
            appStore.refreshInstalledApps()
            await engine.refresh()
        }
    }

    private var activityInstrumentHero: some View {
        let dates = history.records.map(\.date)
        return TimelineView(.everyMinute) { context in
            let now = context.date
            let counts = ActivityTile.dailyCounts(dates, days: ActivityTile.days, now: now)
            let covered = ActivityTile.coveredDays(
                oldest: dates.min(),
                isFull: dates.count >= HistoryStore.maxRecords,
                days: ActivityTile.days,
                now: now
            )
            let firstKnown = ActivityTile.days - covered
            let levels = ActivityTile.levels(counts.indices.map { $0 >= firstKnown ? counts[$0] : 0 })
            let total6Weeks = counts[firstKnown...].reduce(0, +)
            let todayCount = counts.last ?? 0
            let last7Counts = Array(counts.suffix(7))

            Button {
                windowModel.openWriting(subtab: .history)
            } label: {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("Writing and dictation", systemImage: "waveform")
                            .font(UI.cardTitleFont)
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(UI.captionFont).foregroundStyle(UI.textMuted)
                    }

                    HStack(alignment: .bottom, spacing: 14) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text("\(todayCount)")
                                    .font(UI.statFont.monospacedDigit())
                                    .fixedSize(horizontal: true, vertical: false)
                                    .foregroundStyle(UI.textPrimary)
                                    .contentTransition(.numericText())
                                Text("today")
                                    .font(UI.bodyMediumFont)
                                    .foregroundStyle(UI.textSecondary)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            Text("\(clipboard.items.count) clips · \(prompts.prompts.count) snippets")
                                .font(UI.captionFont.monospacedDigit())
                                .foregroundStyle(UI.textTertiary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 4)

                        // 7-day Weekly Activity Bar Chart (calendar-aligned rolling 7 days)
                        let calendar = Calendar.current
                        let weekdaySymbols = ["S", "M", "T", "W", "T", "F", "S"]
                        let weeklyDays: [WeeklyActivityBarChart.DayActivity] = (0..<last7Counts.count).map { idx in
                            let count = last7Counts[idx]
                            let daysAgo = (last7Counts.count - 1) - idx
                            let date = calendar.date(byAdding: .day, value: -daysAgo, to: now) ?? now
                            let weekdayIndex = max(0, min(6, calendar.component(.weekday, from: date) - 1))
                            let isToday = daysAgo == 0
                            return WeeklyActivityBarChart.DayActivity(
                                day: calendar.startOfDay(for: date),
                                dayLabel: weekdaySymbols[weekdayIndex],
                                count: count,
                                isToday: isToday
                            )
                        }

                        WeeklyActivityBarChart(days: weeklyDays, tint: UI.lokiGreen)
                            .frame(height: 52)

                    }
                    PanelDivider()
                    HStack(alignment: .center, spacing: 8) {
                        Text(covered == ActivityTile.days ? "\(total6Weeks) in 6 weeks" : "\(total6Weeks) in \(covered) complete days")
                            .font(UI.secondaryFont.monospacedDigit())
                            .foregroundStyle(UI.textSecondary)
                        Spacer(minLength: 0)
                        HStack(spacing: 3) {
                            ForEach(0..<6) { week in
                                VStack(spacing: 2) {
                                    ForEach(0..<7) { day in
                                        let index = week * 7 + day
                                        let level = levels[index]
                                        RoundedRectangle(cornerRadius: 1)
                                            .fill(level > 0 ? UI.lokiGreen.opacity(0.28 + Double(level) * 0.18) : UI.textPrimary.opacity(index < firstKnown ? 0.04 : 0.12))
                                            .frame(width: 3, height: 3)
                                    }
                                }
                            }
                        }
                        .accessibilityHidden(true)
                    }
                }
                .padding(UI.cardPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(InteractiveTileButtonStyle())
            .clipShape(RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous))
            .tileSurface()
            .actionTooltip("Open conversion history")
            .accessibilityLabel("\(todayCount) actions today, \(total6Weeks) in the last \(covered) complete days")
        }
    }

    private var permissionsSummary: some View {
        let grantedCount = permissions.requiredGrantedCount
        return Button { windowModel.selection = .permissions } label: {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Label("Mac permissions", systemImage: "lock.shield")
                        .font(UI.cardTitleFont)
                    Spacer()
                    Image(systemName: "arrow.up.right").font(UI.captionFont).foregroundStyle(UI.textMuted)
                }
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("\(grantedCount)").font(UI.statFont.monospacedDigit())
                    Text("of \(permissions.requiredPermissionCount) granted")
                        .font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
                }
                ForEach(permissions.requiredSpecs) { spec in
                    let granted = switch spec.id {
                    case "accessibility": windowModel.accessibilityTrusted
                    case "microphone": stt.microphoneAuthorized
                    case "speech": stt.speechRecognitionAuthorized
                    default: false
                    }
                    HStack(spacing: 6) {
                        Image(systemName: spec.symbol).frame(width: 16)
                        Text(spec.title)
                        Spacer()
                        Image(systemName: granted ? "checkmark" : "exclamationmark.circle")
                            .foregroundStyle(granted ? UI.lokiGreen : UI.caffeinateAccent)
                            .accessibilityLabel(granted ? "Granted" : "Needs access")
                    }
                    .font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
                }
            }
            .padding(UI.cardPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(InteractiveTileButtonStyle())
        .tileSurface()
        .actionTooltip("Review macOS permissions for on-device writing and voice")
        .accessibilityRemoveTraits(.isSelected)
    }

    private var modulesGridSection: some View {
        let activeCount = [
            windowModel.writingEnabled,
            stt.isEnabled,
            caffeinate.isActive,
            clipboard.isEnabled,
            windows.isEnabled,
            prompts.isEnabled,
            redact.isEnabled
        ].filter { $0 }.count

        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text("Toolkit modules")
                    .font(UI.titleFont)
                    .foregroundStyle(UI.textPrimary)
                Spacer()
                Text("\(activeCount) of 7 active")
                    .font(UI.captionFont.monospacedDigit())
                    .foregroundStyle(UI.textTertiary)
            }
            .padding(.horizontal, UI.spaceXS)

            AdaptiveCardGrid(minimumColumnWidth: 290, maximumColumns: 3, spacing: UI.rowSpacing) {
                writingModuleCard
                voiceModuleCard
                keepAwakeModuleCard
                clipboardModuleCard
                windowsModuleCard
                promptsModuleCard
                redactModuleCard
            }
        }
    }

    private var utilitiesGridSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text("System utilities")
                    .font(UI.titleFont)
                    .foregroundStyle(UI.textPrimary)
                Spacer()
            }
            .padding(.horizontal, UI.spaceXS)

            AdaptiveCardGrid(minimumColumnWidth: 290, maximumColumns: 3, spacing: UI.rowSpacing) {
                cleanerModuleCard
                diskModuleCard
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private var writingModuleCard: some View {
        let keyLabel = shortcuts.rightOptionEnabled && shortcuts.writingGestureKey != .off
            ? shortcuts.writingGestureKey.label
            : (shortcuts.activeCombo(.rewrite)?.display ?? "Shortcut")
        return DashboardModuleCard(
            id: "dash.module.writing",
            title: "Writing",
            subtitle: windowModel.writingEnabled
                ? "Rephrase · tone"
                : "Off · turn on to rewrite",
            tint: UI.writingAccent,
            isOn: $windowModel.writingEnabled,
            keycaps: [keyLabel],
            footerMetric: windowModel.writingEnabled
                ? "\(windowModel.defaultTone.displayTitle)"
                : "Disabled",
            actionTitle: "Rephrase",
            actionTooltip: "Open rephrase card at your cursor",
            onAction: {
                let caret = AccessibilityService.shared.getCaretContext()
                FloatingPanelController.shared.show(for: caret)
            },
            onOpenPage: { windowModel.selection = .writing }
        ) {
            WritingObject(tint: UI.writingAccent, isUp: windowModel.writingEnabled)
        }
    }

    private var voiceModuleCard: some View {
        let keyLabel = shortcuts.rightOptionEnabled && shortcuts.voiceGestureKey != .off
            ? shortcuts.voiceGestureKey.label
            : (shortcuts.activeCombo(.dictation)?.display ?? "Shortcut")
        return DashboardModuleCard(
            id: "dash.module.voice",
            title: "Voice",
            subtitle: !stt.isEnabled
                ? "Off · voice dictation"
                : (stt.isRecording ? "Listening naturally…" : "Voice dictation"),
            tint: UI.voiceAccent,
            isOn: $stt.isEnabled,
            keycaps: [keyLabel],
            footerMetric: !stt.isEnabled
                ? "Disabled"
                : (stt.aiPostProcessEnabled ? "Cleanup · \(stt.postProcessTone.displayTitle)" : "Instant speech"),
            actionTitle: stt.isRecording ? "Stop" : "Dictate",
            actionTooltip: stt.isRecording ? "Stop dictation" : "Start voice dictation",
            onAction: { stt.toggleRecording() },
            onOpenPage: { windowModel.selection = .voice }
        ) {
            if stt.isRecording {
                LevelBars(tint: UI.voiceAccent)
            } else {
                VoiceObject(tint: UI.voiceAccent, isUp: stt.isEnabled && shortcuts.rightOptionEnabled)
            }
        }
    }

    private var keepAwakeModuleCard: some View {
        let hasTimer = (caffeinate.session?.endDate != nil)
        let keycaps = shortcuts.activeCombo(.keepAwake).map { [$0.display] } ?? []
        return DashboardModuleCard(
            id: "dash.module.caffeinate",
            title: "Keep Awake",
            subtitle: caffeinate.isActive
                ? "Keep Mac awake"
                : "Normal sleep schedule",
            tint: UI.caffeinateAccent,
            isOn: Binding(get: { caffeinate.isActive }, set: { if $0 != caffeinate.isActive { caffeinate.toggle() } }),
            keycaps: keycaps,
            footerMetric: caffeinate.isActive ? caffeinate.tileText : "Sleeps normally",
            timerProgress: (caffeinate.isActive && hasTimer) ? CoffeeCup.level(for: caffeinate) : nil,
            actionTitle: caffeinate.isActive ? "Stop" : "Start",
            actionTooltip: caffeinate.isActive ? "Allow Mac to sleep" : "Keep Mac awake",
            onAction: { caffeinate.toggle() },
            accessory: {
                if caffeinate.isActive {
                    CaffeinateDurationMenu()
                }
            },
            onOpenPage: { windowModel.selection = .caffeinate }
        ) {
            CoffeeCup(service: caffeinate, tint: UI.caffeinateAccent)
        }
    }

    private var clipboardModuleCard: some View {
        let keycaps = shortcuts.activeCombo(.clipboard).map { [$0.display] } ?? []
        return DashboardModuleCard(
            id: "dash.module.clipboard",
            title: "Clipboard",
            subtitle: !clipboard.isEnabled
                ? "Off · clipboard history"
                : (clipboard.isPaused ? "Paused" : "Clipboard history"),
            tint: UI.clipboardAccent,
            isOn: $clipboard.isEnabled,
            keycaps: keycaps,
            footerMetric: "\(clipboard.items.count) clips",
            actionTitle: "Open history",
            actionTooltip: "Open clipboard history popup (\(shortcuts.display(.clipboard)))",
            onAction: { ClipboardPopupController.shared.show() },
            onOpenPage: { windowModel.selection = .clipboard }
        ) {
            ClipboardStack(
                count: clipboard.items.count,
                tint: UI.clipboardAccent,
                isOn: clipboard.isEnabled && !clipboard.isPaused
            )
        }
    }

    private var windowsModuleCard: some View {
        let keycaps: [String] = {
            if let picker = shortcuts.activeCombo(.windowPicker) {
                return [picker.display]
            }
            return ["⌥W"]
        }()
        return DashboardModuleCard(
            id: "dash.module.windows",
            title: "Windows",
            subtitle: windows.isEnabled
                ? "\(WindowTileLayout.allCases.count) snap layouts"
                : "Off · window snapping",
            tint: UI.windowsAccent,
            isOn: $windows.isEnabled,
            keycaps: keycaps,
            footerMetric: windows.isEnabled
                ? "\(WindowTileLayout.allCases.count) layouts"
                : "Disabled",
            actionTitle: "Open picker",
            actionTooltip: "Open visual window layout picker (\(shortcuts.display(.windowPicker)))",
            onAction: { WindowSnapHUDController.shared.show() },
            onOpenPage: { windowModel.selection = .windows }
        ) {
            WindowObject(layout: windows.lastAppliedLayout, tint: UI.windowsAccent, isUp: windows.isEnabled)
        }
    }

    private var promptsModuleCard: some View {
        let keycaps = shortcuts.activeCombo(.prompts).map { [$0.display] } ?? []
        return DashboardModuleCard(
            id: "dash.module.prompts",
            title: "Snippets",
            subtitle: prompts.isEnabled
                ? "Saved snippets"
                : "Off · snippet library",
            tint: UI.promptsAccent,
            isOn: $prompts.isEnabled,
            keycaps: keycaps,
            footerMetric: "\(prompts.prompts.count) saved",
            actionTitle: "Open snippets",
            actionTooltip: "Open saved snippets popup (\(shortcuts.display(.prompts)))",
            onAction: { PromptsPopupController.shared.show() },
            onOpenPage: { windowModel.selection = .prompts }
        ) {
            PromptsStack(count: prompts.prompts.count, tint: UI.promptsAccent, isOn: prompts.isEnabled)
        }
    }

    private var redactModuleCard: some View {
        DashboardModuleCard(
            id: "dash.module.redact",
            title: "Redact",
            subtitle: redact.isEnabled ? "Hides secrets from Claude Code and Codex" : "Off · secret hiding",
            tint: UI.redactAccent,
            isOn: $redact.isEnabled,
            keycaps: [],
            footerMetric: "\(redact.entries.count) saved",
            actionTitle: "Open vault",
            actionTooltip: "Open the Redact page",
            onAction: { windowModel.selection = .redact },
            onOpenPage: { windowModel.selection = .redact }
        ) {
            RedactObject(count: redact.entries.count, tint: UI.redactAccent, isOn: redact.isEnabled)
        }
    }

    private var cleanerModuleCard: some View {
        let formulaeCount = cleaner.homebrewFormulaeCount
        let subtitle = cleaner.orphanedAppsCount > 0
            ? "\(cleaner.orphanedAppsCount) leftovers (\(AppCleanerProtection.formatBytes(cleaner.orphanedBytes)))"
            : (formulaeCount > 0 ? "\(formulaeCount) formulae · residuals" : "Apps · residual cleaner")
        let footer = formulaeCount > 0
            ? "\(cleaner.installedAppsCount) apps · \(formulaeCount) formulae"
            : "\(cleaner.installedAppsCount) installed · \(cleaner.orphanedAppsCount) leftovers"

        return DashboardModuleCard(
            id: "dash.module.cleaner",
            title: MainSection.cleaner.title,
            subtitle: subtitle,
            tint: UI.cleanerAccent,
            isOn: nil,
            keycaps: [],
            footerMetric: footer,
            actionTitle: "Manage",
            actionTooltip: "Open App Manager to inspect applications, Homebrew formulae, and clean debris",
            onAction: { windowModel.selection = .cleaner },
            onOpenPage: { windowModel.selection = .cleaner }
        ) {
            CleanerObject(tint: UI.cleanerAccent, count: cleaner.orphanedAppsCount)
        }
    }

    private var diskModuleCard: some View {
        let freeGB = Double(disk.freeVolumeBytes) / 1_000_000_000.0
        let totalGB = Double(disk.totalVolumeBytes) / 1_000_000_000.0
        let cleanableBytes = disk.bytes(for: .allClean)
        let usedPct = disk.totalVolumeBytes > 0 ? (Double(disk.usedVolumeBytes) / Double(disk.totalVolumeBytes) * 100.0) : 0.0
        return DashboardModuleCard(
            id: "dash.module.disk",
            title: MainSection.disk.title,
            subtitle: totalGB > 0 ? "\(Int(freeGB.rounded())) GB free of \(Int(totalGB.rounded())) GB" : "\(Int(freeGB.rounded())) GB free",
            tint: UI.diskAccent,
            isOn: nil,
            keycaps: [],
            footerMetric: cleanableBytes > 0
                ? "\(AppCleanerProtection.formatBytes(cleanableBytes)) cleanable"
                : "\(Int(usedPct.rounded()))% volume used",
            actionTitle: "Analyze",
            actionTooltip: "Open Disk Analyzer",
            onAction: { windowModel.selection = .disk },
            onOpenPage: { windowModel.selection = .disk }
        ) {
            StorageDiscObject(tint: UI.diskAccent)
        }
    }

    private var recentConversionsCard: some View {
        let recent = Array(history.records.prefix(3))
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text("Recent rewrites")
                    .font(UI.titleFont)
                    .foregroundStyle(UI.textPrimary)
                Spacer()
                Button("View history") {
                    windowModel.openWriting(subtab: .history)
                }
                .buttonStyle(.plain)
                .font(UI.captionFont)
                .foregroundStyle(UI.textSecondary)
                .actionTooltip("Open Writing history")
            }
            .padding(.horizontal, UI.spaceXS)

            VStack(alignment: .leading, spacing: 10) {
                if recent.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("No rewrites yet")
                            .font(UI.bodyMediumFont)
                            .foregroundStyle(UI.textPrimary)
                        Text("Tap \(shortcuts.writingGestureKey.label) in any text field to see tone suggestions, or double-tap \(shortcuts.writingGestureKey.label) to fix grammar in place.")
                            .font(UI.secondaryFont)
                            .foregroundStyle(UI.textSecondary)
                            .lineSpacing(2)
                    }
                    .padding(.vertical, 6)
                } else {
                    ForEach(Array(recent.enumerated()), id: \.element.id) { idx, record in
                        if idx > 0 {
                            PanelDivider()
                        }
                        recentRewriteRow(record)
                    }
                }
            }
            .padding(UI.cardPadding)
            .frame(maxWidth: .infinity, minHeight: 112, maxHeight: .infinity, alignment: .topLeading)
            .cardSurface()
        }
    }

    private func recentRewriteRow(_ record: ConversionRecord) -> some View {
        let isCopied = history.copiedRecordId == record.id
        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(TonePreset(rawValue: record.tone)?.displayTitle ?? record.tone)
                        .font(UI.captionFont)
                        .foregroundStyle(UI.writingAccent)
                        .lineLimit(1)
                    if let app = record.appName {
                        Text(app)
                            .font(UI.captionFont)
                            .foregroundStyle(UI.textTertiary)
                            .lineLimit(1)
                    }
                    Spacer()
                }
                Text(ClipboardPopupView.oneLine(record.convertedText))
                    .font(UI.secondaryFont)
                    .foregroundStyle(UI.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            ActionIconButton(
                id: "dash.history.\(record.id).copy",
                symbol: isCopied ? "checkmark" : "doc.on.doc",
                label: isCopied ? "Copied" : "Copy rewrite",
                tint: isCopied ? UI.lokiGreen : UI.textSecondary,
                isActive: isCopied
            ) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(record.convertedText, forType: .string)
                history.copyRecord(record)
            }
        }
    }
}

/// Companion object tile retained for `DockTilesTests` and isolated previews.
struct OnDeviceTile: View {
    let modelName: String
    let isOnline: Bool
    var onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("100%")
                        .font(UI.figureFont)
                        .foregroundStyle(UI.textPrimary)
                    Text("on-device · 0 B sent")
                        .font(UI.secondaryFont.monospacedDigit())
                        .foregroundStyle(UI.textSecondary)
                        .lineLimit(1)
                }
                Spacer()
                ChipObject(
                    topLabel: "ON",
                    bottomLabel: "DEVICE",
                    tint: UI.modelsAccent,
                    isUp: isOnline
                )
                .frame(height: 51, alignment: .top)
                .accessibilityHidden(true)
            }
            .padding(UI.spaceMD)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(InteractiveTileButtonStyle())
        .tileSurface()
        .actionTooltip("100% on-device · click to open Models")
        .accessibilityLabel("100 percent on this Mac, 0 bytes sent externally, \(modelName)")
    }
}

/// Module launch actions, status and shortcuts on the Dashboard.
private struct DashboardModuleCard<Object: View, Accessory: View>: View {
    let id: String
    let title: String
    let subtitle: String
    let tint: Color
    var isOn: Binding<Bool>?
    let keycaps: [String]
    let footerMetric: String
    var timerProgress: Double? = nil
    var actionTitle: String? = nil
    var actionTooltip: String? = nil
    var onAction: (() -> Void)? = nil
    @ViewBuilder var accessory: Accessory
    let onOpenPage: () -> Void
    @ViewBuilder var object: Object


    init(
        id: String,
        title: String,
        subtitle: String,
        tint: Color,
        isOn: Binding<Bool>?,
        keycaps: [String],
        footerMetric: String,
        timerProgress: Double? = nil,
        actionTitle: String? = nil,
        actionTooltip: String? = nil,
        onAction: (() -> Void)? = nil,
        @ViewBuilder accessory: () -> Accessory = { EmptyView() },
        onOpenPage: @escaping () -> Void,
        @ViewBuilder object: () -> Object
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.tint = tint
        self.isOn = isOn
        self.keycaps = keycaps
        self.footerMetric = footerMetric
        self.timerProgress = timerProgress
        self.actionTitle = actionTitle
        self.actionTooltip = actionTooltip
        self.onAction = onAction
        self.accessory = accessory()
        self.onOpenPage = onOpenPage
        self.object = object()
    }

    var body: some View {
        let isActive = isOn?.wrappedValue ?? true
        VStack(alignment: .leading, spacing: 0) {
            // Top interactive body: clicking opens the module's page
            HStack(alignment: .center, spacing: 10) {
                Button(action: onOpenPage) {
                    HStack(alignment: .center, spacing: 10) {
                        object
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(title)
                                .font(UI.cardTitleFont)
                                .foregroundStyle(UI.textPrimary)
                            Text(subtitle)
                                .font(UI.secondaryFont)
                                .foregroundStyle(UI.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }

                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(InteractiveTileButtonStyle())
                .actionTooltip("Open \(title) settings", hoverId: id)

                if let isOnBinding = isOn {
                    HStack(spacing: 4) {
                        accessory
                        ModuleSwitch(title, isOn: isOnBinding)
                    }
                }
            }
            .padding(.horizontal, UI.compactCardHorizontalInset)
            .padding(.top, 13)
            .padding(.bottom, 11)
            .frame(maxWidth: .infinity, minHeight: 64, maxHeight: 64, alignment: .leading)
            if isActive, let progress = timerProgress {
                GeometryReader { geometry in
                    Rectangle().fill(tint)
                        .frame(width: geometry.size.width * min(1, max(0, progress)))
                }
                .frame(height: 2)
                .accessibilityHidden(true)
            } else {
                PanelDivider()
            }

            // Bottom recessed telemetry & shortcut bar
            HStack(spacing: 6) {
                ForEach(keycaps, id: \.self) { cap in
                    Keycap(cap)
                }

                Text(footerMetric)
                    .font(UI.captionFont.monospacedDigit())
                    .foregroundStyle(UI.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                if let actionTitle, let onAction {
                    Button(actionTitle) {
                        onAction()
                    }
                    .buttonStyle(PanelButtonStyle())
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(!isActive && title != "Keep Awake")
                    .actionTooltip(actionTooltip ?? actionTitle, enabled: isActive || title == "Keep Awake")
                }
            }
            .padding(.horizontal, UI.compactCardHorizontalInset)
            .padding(.vertical, UI.spaceSM)
            .background(UI.surfaceInset.opacity(0.68))
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous))
        .tileSurface()
    }
}
