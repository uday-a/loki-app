import AppKit
import SwiftUI

public enum WritingSubtab: String, CaseIterable, Identifiable, Sendable {
    case preferences = "Preferences"
    case applications = "Applications"
    case history = "History"

    public var id: String { rawValue }

    public var symbolName: String {
        switch self {
        case .preferences: return "slider.horizontal.3"
        case .applications: return "square.grid.2x2"
        case .history: return "clock.arrow.circlepath"
        }
    }
}
public struct WritingModuleView: View {
    @Bindable private var windowModel = MainWindowModel.shared
    @Bindable private var appStore = AppFilterStore.shared
    @Bindable private var historyStore = HistoryStore.shared
    @Bindable private var languages = LanguagePreferences.shared
    @Bindable private var shortcuts = ShortcutStore.shared
    @AppStorage(WritingModule.suggestionTimeoutKey) private var suggestionTimeout = WritingModule.defaultSuggestionTimeout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHistoryExpanded: Bool = false
    @State private var historyDisplayLimit: Int = 8

    public init() {}

    public var body: some View {
        DetailPageScaffold(
            title: "Writing",
            subtitle: "Fix grammar and rewrite in any app, on this Mac.",
            tint: UI.writingAccent,
            trailing: { ModuleSwitch("Writing", isOn: $windowModel.writingEnabled) }
        ) {
            switch windowModel.writingSubtab {
            case .preferences:
                writingDesk
                tonePalette
                floatingIconCard
                suggestionsCard
                shortcutsCard
            case .applications:
                applicationsCard
            case .history:
                historyCard
            }
        }
        .pageNavigation(selection: windowModel.writingSubtab.rawValue) {
            PageTabs(label: "Writing views", items: WritingSubtab.allCases,
                     selection: $windowModel.writingSubtab, title: { $0 == .preferences ? "Overview" : $0.rawValue })
        }
        .task {
            windowModel.syncFromController()
            appStore.refreshInstalledApps()
        }
        .onChange(of: windowModel.writingSubtab, initial: true) { _, tab in
            if tab == .history { isHistoryExpanded = true }
        }
        .alert("Disable Loki in all applications?", isPresented: $appStore.isConfirmingDisableAll) {
            Button("Disable all apps", role: .destructive) { appStore.disableAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This turns off the floating icon and writing suggestions in all \(appStore.apps.count) installed applications. You can re-enable all apps anytime.")
        }
        .alert("Clear rewrite history?", isPresented: $historyStore.isConfirmingClear) {
            Button("Clear history", role: .destructive) { historyStore.clear() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes all \(historyStore.records.count) saved rewrite records. You can undo it right after clearing.")
        }
    }

    private var writingDesk: some View {
        let last = historyStore.records.first
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 15) {
                WritingObject(tint: UI.writingAccent, isUp: windowModel.writingEnabled)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 14) {
                    if let last {
                        HStack(alignment: .firstTextBaseline) {
                            Label("Latest rewrite", systemImage: "pencil.line")
                                .font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
                            Spacer(minLength: 4)
                            Text(last.date, format: .relative(presentation: .named)).font(UI.secondaryFont.monospacedDigit()).foregroundStyle(UI.textMuted)
                        }
                        // A quote, not a figure: smaller than the page title so it never truncates mid-word.
                        Text(last.convertedText)
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(UI.textPrimary)
                            .lineLimit(3)
                            .frame(maxWidth: UI.contentMaxWidth, alignment: .leading)
                            .textSelection(.enabled)
                        if last.originalText != last.convertedText, !last.originalText.isEmpty {
                            (Text("Original  ").fontWeight(.semibold) + Text(last.originalText))
                                .font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
                                .lineLimit(2)
                                .frame(maxWidth: UI.contentMaxWidth, alignment: .leading)
                        }
                    } else {
                        Text(windowModel.writingEnabled ? "Rewrite selected text" : "Turn on Writing to rewrite")
                            .font(UI.leadFont)
                        Text("Select text in another app, or open the rephrase card to type a draft.")
                            .font(UI.bodyFont).foregroundStyle(UI.textSecondary)
                    }
                    HStack(spacing: UI.spaceSM) {
                        Button(windowModel.writingEnabled ? "Open rephrase card" : "Turn on Writing") {
                            if windowModel.writingEnabled {
                                let caret = AccessibilityService.shared.getCaretContext()
                                FloatingPanelController.shared.show(for: caret)
                            } else {
                                windowModel.writingEnabled = true
                            }
                        }
                        .buttonStyle(PanelButtonStyle(isPrimary: true))
                        .actionTooltip(windowModel.writingEnabled ? "Open the rephrase card at your cursor" : "Enable writing suggestions")
                        if let last {
                            Button(historyStore.copiedRecordId == last.id ? "Copied" : "Copy saved text") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(last.convertedText, forType: .string)
                                historyStore.copyRecord(last)
                            }
                            .buttonStyle(PanelButtonStyle()).actionTooltip("Copy the latest saved text")
                            Spacer()
                            Button("View history") { windowModel.writingSubtab = .history }
                                .buttonStyle(PanelButtonStyle()).actionTooltip("View rewrite history")
                        }
                    }
                }
            }
        }
        .moduleLead()
    }

    private var tonePalette: some View {
        ModuleSection("Default rewrite tone", symbol: "textformat") {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: UI.spaceMD), count: 4), spacing: UI.spaceMD) {
                ForEach(TonePreset.allCases) { tone in
                    let selected = tone == windowModel.defaultTone
                    Button {
                        windowModel.defaultTone = tone
                        SuggestionsViewModel.lastUsedTone = tone
                    } label: {
                        VStack(alignment: .leading, spacing: UI.spaceSM) {
                            HStack {
                                Image(systemName: tone.icon)
                                Spacer()
                                if selected { Image(systemName: "checkmark.circle.fill") }
                            }
                            .font(.system(size: 14, weight: .medium))
                            .frame(height: 20)
                            .foregroundStyle(selected ? UI.writingAccent : UI.textSecondary)
                            Text(tone.displayTitle).font(UI.bodyMediumFont)
                            Text(toneDetail(tone)).font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(UI.spaceMD)
                        .cardSurface(isSelected: selected)
                        .overlay {
                            if selected {
                                RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous)
                                    .strokeBorder(UI.writingAccent.opacity(0.6))
                            }
                        }
                        .contentShape(Rectangle())
                        .animation(reduceMotion ? nil : UI.Motion.quick, value: selected)
                    }
                    .buttonStyle(InteractiveTileButtonStyle())
                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                    .actionTooltip("Use \(tone.displayTitle) as the default rewrite tone")
                }
            }
        }
    }

    private func toneDetail(_ tone: TonePreset) -> String {
        switch tone {
        case .fixAndPolish: "Fix grammar and typos"
        case .professional: "Use workplace phrasing"
        case .concise: "Cut filler and repetition"
        case .casual: "Use a conversational tone"
        }
    }

    private var suggestionsCard: some View {
        ModuleDisclosure("Suggestion preferences", symbol: "slider.horizontal.3",
                         summary: "\(languages.writingCode.flatMap(OutputLanguage.name) ?? "Auto language") · \(suggestionTimeout)s timeout") {
            VStack(alignment: .leading, spacing: UI.rowSpacing) {
                IconRow(icon: "globe", label: "Writing language", info: "Auto keeps the language of the text at your cursor; choosing a language translates and rewrites into that language.") {
                    LanguagePicker(selection: $languages.writing)
                }
                PanelDivider(inset: UI.rowLabelInset)
                IconRow(icon: "arrow.triangle.2.circlepath", label: "Remember last used tone", info: "Opens the rephrase card on whichever tone you picked most recently instead of resetting to the default tone.") {
                    ModuleSwitch("Remember last used tone", isOn: $windowModel.rememberLastTone)
                }
                PanelDivider(inset: UI.rowLabelInset)
                IconRow(icon: "timer", label: "Suggestion timeout", info: "How long Writing waits for each suggestion to finish.") {
                    Stepper(suggestionTimeout == 1 ? "1 second" : "\(suggestionTimeout) seconds",
                            value: $suggestionTimeout, in: WritingModule.suggestionTimeoutRange)
                        .font(UI.bodyFont.monospacedDigit())
                        .accessibilityLabel("Suggestion timeout")
                        .accessibilityValue("\(suggestionTimeout) seconds")
                        .actionTooltip("Set how long to wait for a writing suggestion")
                }
            }
        }
    }

    private var floatingIconCard: some View {
        ModuleSection("Floating icon", symbol: "cursorarrow.rays") {
            VStack(alignment: .leading, spacing: UI.rowSpacing) {
                IconRow(icon: "sparkles.rectangle.stack", label: "Show the icon in text fields", info: "Displays a small floating Loki badge beside active text fields; hover or click it to see tone suggestions.") {
                    ModuleSwitch("Show floating icon in text fields", isOn: $windowModel.showFloatingIcon)
                }
                PanelDivider()
                VStack(alignment: .leading, spacing: 10) {
                    Text("Icon position")
                        .font(UI.secondaryFont)
                        .foregroundStyle(UI.textSecondary)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 96, maximum: 140), spacing: UI.spaceMD)], alignment: .leading, spacing: UI.spaceMD) {
                        ForEach(IconAnchor.allCases, id: \.self) { spot in
                            anchorOption(spot)
                        }
                    }
                }
            }
        }
    }

    private var shortcutsCard: some View {
        ModuleDisclosure("Writing shortcuts", symbol: "keyboard", summary: shortcuts.rightOptionEnabled ? shortcuts.writingGestureKey.label : "Modifier off") {
            VStack(alignment: .leading, spacing: UI.rowSpacing) {
                IconRow(
                    icon: "keyboard",
                    label: "Tap for suggestions · Double-tap quick fix key",
                    info: "Single-tap this modifier key to open tone suggestions at the caret; double-tap it to fix grammar in place."
                ) {
                    LokiDropdownPill(shortcuts.rightOptionEnabled ? shortcuts.writingGestureKey.label : "Off") {
                        ForEach(ModifierTriggerKey.allCases) { key in
                            Button {
                                if key == .off {
                                    shortcuts.writingGestureKey = .off
                                } else {
                                    shortcuts.rightOptionEnabled = true
                                    shortcuts.writingGestureKey = key
                                }
                            } label: {
                                if shortcuts.writingGestureKey == key {
                                    Label(key.label, systemImage: "checkmark")
                                } else {
                                    Text(key.label)
                                }
                            }
                        }
                    }
                    .actionTooltip("Choose the key that opens writing suggestions")
                }
                PanelDivider(inset: UI.rowLabelInset)
                IconRow(icon: "character.cursor.ibeam", label: "Open rephrase card at caret", info: "Opens the rephrase card for the selected text or current sentence.") {
                    ShortcutRecorder(action: .rewrite)
                }
                PanelDivider(inset: UI.rowLabelInset)
                IconRow(icon: "list.bullet.rectangle.portrait", label: "Show tone suggestions at caret", info: "Global shortcut to open the 4-tone suggestion list at your cursor.") {
                    ShortcutRecorder(action: .suggestions)
                }
                PanelDivider(inset: UI.rowLabelInset)
                IconRow(icon: "wand.and.stars", label: "Quick-fix grammar in place", info: "Global shortcut to fix grammar and typos in place without opening the card.") {
                    ShortcutRecorder(action: .quickFix)
                }
            }
        }
    }

    private var applicationsCard: some View {
        let enabled = appStore.apps.filter { appStore.isAppEnabled(bundleId: $0.id) }.count
        return ModuleSection("Writing in apps", symbol: "app.dashed") {
            if !appStore.apps.isEmpty {
                Text("\(enabled) of \(appStore.apps.count) apps enabled")
                    .font(UI.bodyMediumFont.monospacedDigit())
                ProgressView(value: Double(enabled), total: Double(appStore.apps.count))
                    .tint(UI.writingAccent)
                    .accessibilityLabel("Apps enabled for Writing")
            }
            applicationsContent
        }
    }

    private var historyCard: some View {
        DisclosureGroup(isExpanded: $isHistoryExpanded) {
            historyContent.padding(.top, UI.spaceMD)
        } label: {
            VStack(alignment: .leading, spacing: UI.spaceXS) {
                HStack(spacing: UI.spaceSM) {
                    Image(systemName: "clock.arrow.circlepath")
                        .foregroundStyle(UI.writingAccent).accessibilityHidden(true)
                    Text("Rewrite history")
                }
                .font(UI.titleFont)
                Text(historyStore.persistenceError == nil
                     ? "\(historyStore.records.count) saved on this Mac"
                     : "History changes could not be saved")
                    .font(UI.secondaryFont)
                    .foregroundStyle(UI.textSecondary)
            }
        }
        .disclosureGroupStyle(FullWidthDisclosureStyle(
            tooltip: isHistoryExpanded ? "Collapse rewrite history" : "Expand rewrite history",
            headerPadding: UI.spaceMD
        ))
    }

    // MARK: - 2. Applications Subtab

    @ViewBuilder
    private var applicationsContent: some View {
        SearchFieldWell(
            "Search apps or categories…",
            text: $appStore.searchQuery,
            clearID: "apps.search.clear"
        ) {
            if appStore.isScanning && !appStore.apps.isEmpty {
                LoadingRow("Reading installed apps…")
                    .padding(.horizontal, 6)
            }
            Divider().frame(height: 16)
            Button(appStore.areAllCategoriesCollapsed ? "Expand all" : "Collapse all") {
                withAnimation(reduceMotion ? nil : UI.Motion.standard) {
                    appStore.toggleAllCategoriesCollapsed()
                }
            }
            .buttonStyle(PanelButtonStyle())
            .disabled(appStore.apps.isEmpty)
            .actionTooltip(appStore.areAllCategoriesCollapsed ? "Expand all application categories" : "Collapse all application categories", enabled: !appStore.apps.isEmpty)

            Button("Enable all") { appStore.enableAll() }
                .buttonStyle(PanelButtonStyle())
                .disabled(appStore.disabledBundleIds.isEmpty)
                .actionTooltip(appStore.disabledBundleIds.isEmpty ? "Loki is already on in every app" : "Enable Loki in all installed apps")
            let canDisableAll = !appStore.apps.isEmpty && appStore.disabledBundleIds.count < appStore.apps.count
            Button("Disable all…") { appStore.isConfirmingDisableAll = true }
                .buttonStyle(PanelButtonStyle(isDestructive: true))
                .disabled(!canDisableAll)
                .actionTooltip("Disable Loki in all installed apps", enabled: canDisableAll)
        }

        if appStore.apps.isEmpty && appStore.isScanning {
            LoadingRow("Reading installed apps…")
            .padding(.vertical, 32)
            .frame(maxWidth: .infinity, alignment: .center)
        } else {
            let groups = appStore.groupedFilteredApps
            if groups.isEmpty {
                VStack(spacing: 10) {
                    Text("No applications match \"\(appStore.searchQuery)\"")
                        .font(UI.bodyFont)
                        .foregroundStyle(UI.textSecondary)
                    Button("Clear search") { appStore.searchQuery = "" }
                        .buttonStyle(PanelButtonStyle())
                        .actionTooltip("Clear the application search")
                }
                .padding(.vertical, 32)
                .frame(maxWidth: .infinity, alignment: .center)
            } else {
                LazyVStack(alignment: .leading, spacing: UI.rowSpacing) {
                    ForEach(groups, id: \.category.id) { group in
                        AppFilterCategoryCard(category: group.category, apps: group.apps, appStore: appStore)
                    }
                }
            }
        }
    }

    // MARK: - 3. History Subtab

    @ViewBuilder
    private var historyContent: some View {
        if let persistenceMessage = historyStore.persistenceMessage {
            Label(persistenceMessage, systemImage: "exclamationmark.triangle.fill")
                .font(UI.secondaryFont)
                .foregroundStyle(UI.stateError)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, UI.spaceSM)
        }

        if let undoMessage = historyStore.lastDeletedMessage, historyStore.lastDeletedSnapshot != nil {
            AutoDismissBanner(
                id: "history.undo",
                icon: "arrow.uturn.backward.circle.fill",
                tint: UI.accent,
                message: undoMessage,
                actionTitle: "Undo",
                actionTooltip: "Restore deleted records",
                onAction: {
                    withAnimation(reduceMotion ? nil : UI.Motion.quick) {
                        historyStore.undoDelete()
                    }
                },
                onDismiss: {
                    withAnimation(reduceMotion ? nil : UI.Motion.quick) {
                        historyStore.dismissUndoBanner()
                    }
                }
            )
        }

        if historyStore.records.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 30, weight: .regular))
                    .foregroundStyle(UI.textMuted)
                Text(historyStore.persistenceError == nil ? "No rewrites yet" : "No rewrites in this view")
                    .font(UI.cardTitleFont)
                    .foregroundStyle(UI.textPrimary)
                Text("Tap \(shortcuts.writingGestureKey.label) in any text field or hold \(shortcuts.voiceGestureKey.label) to dictate. Applied rewrites appear here.")
                    .font(UI.secondaryFont)
                    .foregroundStyle(UI.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
        } else {
            SearchFieldWell(
                "Search rewrites, tones, or apps (e.g. Slack)…",
                text: $historyStore.searchQuery,
                clearID: "history.search.clear"
            ) {
                Divider().frame(height: 16)
                Button(role: .destructive) {
                    historyStore.isConfirmingClear = true
                } label: {
                    Label("Clear all…", systemImage: "trash")
                }
                .buttonStyle(PanelButtonStyle(isDestructive: true))
                .actionTooltip("Clear all rewrite history")
            }

            let displayed = historyStore.filteredRecords
            if displayed.isEmpty {
                VStack(spacing: 10) {
                    Text("No rewrites match \"\(historyStore.searchQuery)\"")
                        .font(UI.bodyFont)
                        .foregroundStyle(UI.textSecondary)
                    Button("Clear search") {
                        historyStore.searchQuery = ""
                    }
                    .buttonStyle(PanelButtonStyle())
                    .actionTooltip("Clear the history search")
                }
                .padding(.vertical, 32)
                .frame(maxWidth: .infinity, alignment: .center)
            } else {
                let visibleRecords = Array(displayed.prefix(historyDisplayLimit))
                let days = Dictionary(grouping: visibleRecords) { Calendar.current.startOfDay(for: $0.date) }
                LazyVStack(alignment: .leading, spacing: UI.rowSpacing) {
                    ForEach(days.keys.sorted(by: >), id: \.self) { day in
                        Text(day.formatted(date: .abbreviated, time: .omitted))
                            .font(UI.bodyMediumFont)
                            .foregroundStyle(UI.textSecondary)
                            .accessibilityAddTraits(.isHeader)
                            .padding(.top, 6)
                        ForEach(days[day] ?? []) { record in
                            recordRow(record)
                        }
                    }
                }

                if displayed.count > visibleRecords.count {
                    HStack(spacing: UI.spaceSM) {
                        Text("Showing \(visibleRecords.count) of \(displayed.count) rewrites")
                            .font(UI.secondaryFont.monospacedDigit())
                            .foregroundStyle(UI.textSecondary)
                        Spacer()
                        Button("Show 20 more") {
                            withAnimation(reduceMotion ? nil : UI.Motion.standard) {
                                historyDisplayLimit += 20
                            }
                        }
                        .buttonStyle(PanelButtonStyle())
                        .actionTooltip("Load the next 20 rewrites")

                        if displayed.count - visibleRecords.count > 20 {
                            Button("Show all (\(displayed.count))") {
                                withAnimation(reduceMotion ? nil : UI.Motion.standard) {
                                    historyDisplayLimit = displayed.count
                                }
                            }
                            .buttonStyle(PanelButtonStyle())
                            .actionTooltip("Load all \(displayed.count) rewrites")
                        }
                    }
                    .padding(.top, UI.spaceXS)
                }
            }
        }
    }

    @ViewBuilder
    private func recordRow(_ record: ConversionRecord) -> some View {
        let isCopied = historyStore.copiedRecordId == record.id
        VStack(alignment: .leading, spacing: UI.rowSpacing) {
            HStack(spacing: UI.spaceSM) {
                BadgePill(TonePreset(rawValue: record.tone)?.displayTitle ?? record.tone, isAccent: true)
                if let appName = record.appName {
                    BadgePill(appName)
                }
                Spacer()
                Text(record.date.formatted(date: .abbreviated, time: .shortened))
                    .font(UI.secondaryFont.monospacedDigit())
                    .foregroundStyle(UI.textMuted)

                HStack(spacing: 2) {
                    ActionIconButton(
                        id: "history.\(record.id).copy",
                        symbol: isCopied ? "checkmark" : "doc.on.doc",
                        label: isCopied ? "Copied" : "Copy converted text",
                        tint: isCopied ? UI.lokiGreen : UI.textSecondary,
                        isActive: isCopied
                    ) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(record.convertedText, forType: .string)
                        historyStore.copyRecord(record)
                    }

                    InlineConfirmDeleteButton(
                        id: "history.\(record.id).delete",
                        tooltip: "Delete record",
                        confirmLabel: "Delete",
                        confirmTooltip: "Delete rewrite record"
                    ) {
                        historyStore.remove(record)
                    }
                }
            }

            PanelDivider()

            VStack(alignment: .leading, spacing: UI.spaceSM) {
                let previewOrig = record.originalText.count > 400 ? String(record.originalText.prefix(400)) + "…" : record.originalText
                let previewCorr = record.convertedText.count > 400 ? String(record.convertedText.prefix(400)) + "…" : record.convertedText
                Text(WordDiff.originalDiffAttributed(original: previewOrig, corrected: previewCorr, fontSize: 12))
                    .lineSpacing(2.5)
                    .lineLimit(3)

                HStack(alignment: .top, spacing: 8) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(UI.accent)
                        .frame(width: 2.5)
                        .padding(.vertical, 2)
                    Text(WordDiff.correctedDiffAttributed(original: previewOrig, corrected: previewCorr, fontSize: 13))
                        .lineSpacing(2.5)
                        .lineLimit(4)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(UI.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    // MARK: - Anchor Option Picker

    private func anchorOption(_ spot: IconAnchor) -> some View {
        let selected = windowModel.iconAnchor == spot
        let offset: CGSize = switch spot {
        case .bottomRight: CGSize(width: 37, height: 20)
        case .bottomLeft: CGSize(width: -37, height: 20)
        case .topRight: CGSize(width: 37, height: -20)
        case .topLeft: CGSize(width: -37, height: -20)
        case .nearCaret: CGSize(width: 9, height: 0)
        }
        return Button {
            windowModel.iconAnchor = spot
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous)
                        .fill(selected ? UI.writingAccent.opacity(0.12) : UI.surfaceInset)
                        .overlay {
                            if !selected {
                                RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous)
                                    .stroke(UI.controlBorder, lineWidth: 1)
                            }
                        }
                        .frame(width: 70, height: 36)
                    VStack(alignment: .leading, spacing: 5) {
                        Capsule().fill(UI.textPrimary.opacity(0.18)).frame(width: 38, height: 3)
                        Capsule().fill(UI.textPrimary.opacity(0.11)).frame(width: 26, height: 3)
                    }
                    .frame(width: 54, height: 20, alignment: .topLeading)
                    if spot == .nearCaret {
                        Rectangle()
                            .fill(UI.textPrimary.opacity(0.55))
                            .frame(width: 1.5, height: 14)
                            .offset(x: -3)
                    }
                    Circle()
                        .fill(selected ? UI.writingAccent : UI.textTertiary.opacity(0.65))
                        .frame(width: 11, height: 11)
                        .scaleEffect(selected ? 1.12 : 1.0)
                        .offset(x: offset.width, y: offset.height)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 64)
                Text(shortTitle(for: spot))
                    .font(UI.captionFont)
                    .foregroundStyle(selected ? UI.textPrimary : UI.textSecondary)
            }
            .frame(maxWidth: .infinity)
            .animation(reduceMotion ? nil : UI.Motion.standard, value: selected)
        }
        .buttonStyle(ScalePressButtonStyle())
        .actionTooltip("Place floating icon at \(shortTitle(for: spot).lowercased())")
        .accessibilityLabel("Floating icon position: \(shortTitle(for: spot))")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func shortTitle(for spot: IconAnchor) -> String {
        switch spot {
        case .bottomRight: return "Bottom right"
        case .bottomLeft: return "Bottom left"
        case .topRight: return "Top right"
        case .topLeft: return "Top left"
        case .nearCaret: return "Near cursor"
        }
    }
}
