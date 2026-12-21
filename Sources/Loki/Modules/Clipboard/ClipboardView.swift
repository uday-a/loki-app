import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Clipboard page: what the module is doing, what it keeps and skips, and
/// the latest copies. The history popup (⌥V) is where you search and paste.
public struct ClipboardView: View {
    @Bindable private var clipboard = ClipboardService.shared
    @Bindable private var shortcuts = ShortcutStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var format: ClipboardKind?

    public init() {}

    private struct Choice: Identifiable {
        let value: Int
        let title: String
        var id: Int { value }
    }

    private static let pauseChoices = [Choice(value: 0, title: "Off"), Choice(value: 15, title: "15 min"),
                                       Choice(value: 60, title: "1 hr"), Choice(value: -1, title: "Until resumed")]

    public var body: some View {
        DetailPageScaffold(
            title: "Clipboard",
            subtitle: "Search and paste saved copies on this Mac.",
            tint: UI.clipboardAccent,
            trailing: {
                HStack(spacing: UI.spaceMD) {
                    Button("Open history") { ClipboardPopupController.shared.show() }
                        .buttonStyle(PanelButtonStyle())
                        .disabled(!clipboard.isEnabled)
                        .actionTooltip(clipboard.isEnabled ? "Open clipboard history (\(shortcuts.display(.clipboard)))" : "Turn on Clipboard to open history")
                    ModuleSwitch("Clipboard", isOn: $clipboard.isEnabled)
                }
            }
        ) {
            latestCopy

            if let message = clipboard.persistenceMessage {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(UI.secondaryFont)
                    .foregroundStyle(UI.stateError)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let note = Self.accessNote() {
                HStack(spacing: UI.rowSpacing) {
                    Label(note, systemImage: "exclamationmark.triangle").font(UI.secondaryFont)
                        .foregroundStyle(UI.stateError).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Open Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy")!)
                    }
                    .buttonStyle(PanelButtonStyle())
                    .actionTooltip("Open macOS Privacy & Security settings")
                }
            }

            if !clipboard.items.isEmpty {
                OverviewColumns {
                    recentCopies
                } secondary: {
                    savedActivity
                }
            }

            ModuleDisclosure("History settings", symbol: "clock.arrow.circlepath",
                             summary: "\(clipboard.historyLimit.formatted()) items · \(Self.daysTitle(clipboard.keepDays))") {
                VStack(alignment: .leading, spacing: UI.rowSpacing) {
                    IconRow(icon: "tray.full.fill", label: "Keep the last") {
                        ChoicePills(ClipboardService.limitChoices.map { Choice(value: $0, title: "\($0)") }, title: \.title,
                                    isSelected: { $0.value == clipboard.historyLimit },
                                    select: { clipboard.historyLimit = $0.value },
                                    tooltip: { "Keep the last \($0.title) copies" })
                    }
                    PanelDivider(inset: UI.rowLabelInset)
                    IconRow(icon: "calendar", label: "For") {
                        ChoicePills(ClipboardService.keepDayChoices.map { Choice(value: $0, title: Self.daysTitle($0)) },
                                    title: \.title, isSelected: { $0.value == clipboard.keepDays },
                                    select: { clipboard.keepDays = $0.value },
                                    tooltip: { $0.value == 0 ? "Keep copies until you delete them" : "Delete copies older than \($0.title)" })
                    }
                    PanelDivider(inset: UI.rowLabelInset)
                    IconRow(icon: "pause.circle.fill", label: "Pause saving") {
                        ChoicePills(Self.pauseChoices, title: \.title, isSelected: { pauseSelected($0.value) },
                                    select: { choice in
                                        switch choice.value {
                                        case 0: clipboard.resume()
                                        case -1: clipboard.pause(for: nil)
                                        default: clipboard.pause(for: Double(choice.value) * 60)
                                        }
                                    },
                                    tooltip: { choice in
                                        switch choice.value {
                                        case 0: return "Keep saving copies"
                                        case -1: return "Pause saving until you resume"
                                        default: return "Pause saving for \(choice.title)"
                                        }
                                    })
                    }
                    PanelDivider(inset: UI.rowLabelInset)
                    IconRow(icon: "forward.fill", label: "Skip the next copy") {
                        Button(clipboard.skipsNextCopy ? "Skipping…" : "Skip") { clipboard.skipsNextCopy.toggle() }
                            .buttonStyle(PanelButtonStyle(isPrimary: clipboard.skipsNextCopy))
                            .actionTooltip("The next thing you copy isn't saved (a one-off secret)")
                    }
                    PanelDivider(inset: UI.rowLabelInset)
                    IconRow(icon: "command", label: "Open clipboard history shortcut", info: "Global shortcut to open the clipboard popup at your caret.") {
                        ShortcutRecorder(action: .clipboard)
                    }
                    PanelDivider(inset: UI.rowLabelInset)
                    IconRow(icon: "trash.fill", label: "Clear history") {
                        if clipboard.clearedItems != nil {
                            Button("Undo") { clipboard.undoClear() }
                                .buttonStyle(PanelButtonStyle())
                                .actionTooltip("Restore cleared clipboard items")
                        }
                        Button("Clear…") { clipboard.isConfirmingClear = true }
                            .buttonStyle(PanelButtonStyle(isDestructive: true))
                            .disabled(clipboard.items.isEmpty)
                            .actionTooltip("Clear all saved clipboard items", enabled: !clipboard.items.isEmpty)
                    }
                }
                Text(footer).font(UI.captionFont).foregroundStyle(UI.textSecondary)
            }

            ModuleDisclosure("Clipboard privacy", symbol: "hand.raised",
                             summary: "\(clipboard.ignoredApps.count.formatted()) ignored apps") {
                VStack(alignment: .leading, spacing: UI.rowSpacing) {
                    IconRow(icon: "iphone.gen3", label: "Save copies from your other devices") {
                        ModuleSwitch("Save copies from your other devices", isOn: $clipboard.savesRemoteCopies)
                    }
                    PanelDivider(inset: UI.rowLabelInset)
                    IconRow(icon: "hand.raised.fill", label: "Don't save from") {
                        Button("Add app…") { addIgnoredApp() }
                            .buttonStyle(PanelButtonStyle())
                            .actionTooltip("Choose apps whose copies should be ignored")
                    }
                    ForEach(clipboard.ignoredApps, id: \.self) { bundleID in
                        PanelDivider(inset: UI.rowLabelInset)
                        let appTitle = Self.appName(bundleID)
                        HStack(spacing: UI.rowSpacing) {
                            AppIcon(bundleID: bundleID)
                            Text(appTitle)
                                .font(UI.bodyFont)
                                .foregroundStyle(UI.textPrimary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer()
                            InlineConfirmDeleteButton(
                                id: "clipboard.app.\(bundleID)",
                                symbol: "xmark",
                                tooltip: "Stop ignoring \(appTitle)",
                                confirmLabel: "Remove",
                                confirmTooltip: "Save copies from \(appTitle) again"
                            ) {
                                clipboard.unignoreApp(bundleID: bundleID)
                            }
                        }
                        .padding(.leading, 30)
                    }
                }
                Text("Private copies and passwords from password managers are skipped.")
                    .font(UI.captionFont).foregroundStyle(UI.textSecondary)
            }
        }
        .alert("Clear clipboard history?", isPresented: $clipboard.isConfirmingClear) {
            Button("Clear", role: .destructive) { clipboard.clear() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes all \(clipboard.items.count) saved items, pins included. You can undo it until you copy something new.")
        }
    }

    private var latestCopy: some View {
        // No object here: without its count it read as a blank slip (round 8); the latest copy is the object.
        HStack(alignment: .firstTextBaseline, spacing: UI.spaceMD) {
            VStack(alignment: .leading, spacing: UI.spaceMD) {
                if let item = clipboard.items.first {
                    HStack(spacing: UI.spaceSM) {
                        Label("Latest saved copy", systemImage: item.kind.icon).font(UI.bodyMediumFont)
                        Spacer()
                        AppIcon(bundleID: item.sourceBundleID, isRemote: item.sourceAppName == "Other device")
                        Text(ClipboardPopupView.meta(item, now: Date()))
                            .font(UI.captionFont).foregroundStyle(UI.textSecondary).lineLimit(1)
                    }
                    if item.kind == .image {
                        ClipboardThumb(item: item, large: true)
                    }
                    HStack(spacing: UI.spaceSM) {
                        if item.kind == .color, let swatch = ClipboardContent.hexColor(item.text) {
                            RoundedRectangle(cornerRadius: UI.keycapRadius).fill(Color(nsColor: swatch)).frame(width: 36, height: 36)
                        }
                        Text(String(item.text.prefix(300)))
                            .font(item.kind == .image ? UI.bodyMediumFont : UI.leadFont)
                            .foregroundStyle(UI.textPrimary).lineLimit(3).truncationMode(.tail)
                    }
                    HStack(spacing: UI.spaceMD) {
                        let copied = clipboard.copiedItemId == item.id
                        Button {
                            if clipboard.copy(item, moveToTop: false) { clipboard.markCopied(item) }
                        } label: {
                            Label(copied ? "Copied" : "Copy again", systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(PanelButtonStyle(isPrimary: true))
                        .actionTooltip("Copy this saved item to the clipboard")
                        if let recordingNotice {
                            Text(recordingNotice).font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
                        }
                    }
                } else {
                    Label("Clipboard history", systemImage: "clipboard").font(UI.bodyMediumFont)
                    Text("No saved copies yet").font(UI.leadFont)
                    Text(recordingNotice ?? "Copy text, an image, or a file to start your history.")
                        .font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
                }
            }
        }
        .moduleLead()
    }

    private var recentCopies: some View {
        let ordered = clipboard.orderedItems
        let recent = Array(ordered.lazy.filter { format == nil || $0.kind == format }.prefix(8))
        return ModuleSection("Recent copies", symbol: "square.on.square") {
            if recent.isEmpty {
                Text("No saved items in this format").font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(recent) { item in
                        recentRow(item).padding(.vertical, 7)
                        if item.id != recent.last?.id { PanelDivider() }
                    }
                }
                .animation(reduceMotion ? nil : UI.Motion.standard, value: recent.map(\.id))
            }
        }
    }

    private var savedActivity: some View {
        let counts = Dictionary(grouping: clipboard.items, by: \.kind).mapValues(\.count)
        let formats: [(ClipboardKind, String)] = [(.text, "Text"), (.richText, "Formatted text"), (.image, "Images"), (.files, "Files"), (.color, "Colors")]
        let calendar = Calendar.current
        let now = Date()
        let days = (0..<7).reversed().map { dayOffset -> WeeklyActivityBarChart.DayActivity in
            let targetDate = calendar.date(byAdding: .day, value: -dayOffset, to: now) ?? now
            let dayLetters = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
            let weekday = calendar.component(.weekday, from: targetDate)
            let dayLabel = dayLetters[(weekday - 1) % 7]
            let count = clipboard.items.filter { calendar.isDate($0.lastCopiedAt, inSameDayAs: targetDate) }.count
            return WeeklyActivityBarChart.DayActivity(day: calendar.startOfDay(for: targetDate),
                                                      dayLabel: dayLabel, count: count, isToday: dayOffset == 0)
        }

        return ModuleSection("Formats and activity", symbol: "chart.bar") {
            VStack(alignment: .leading, spacing: UI.spaceSM) {
                formatButton(nil, "All formats", count: clipboard.items.count)
                ForEach(formats, id: \.0) { kind, title in
                    if counts[kind] != nil || format == kind {
                        formatButton(kind, title, count: counts[kind, default: 0])
                    }
                }
                PanelDivider()
                Text("Last seven days").font(UI.bodyMediumFont)
                WeeklyActivityBarChart(days: days, tint: UI.clipboardAccent).frame(maxWidth: .infinity).frame(height: 54)
            }
        }
    }

    private func formatButton(_ kind: ClipboardKind?, _ title: String, count: Int) -> some View {
        let selected = format == kind
        return Button { format = kind } label: {
            HStack(spacing: UI.spaceSM) {
                Image(systemName: kind?.icon ?? "tray.full").frame(width: 16).foregroundStyle(UI.clipboardAccent)
                Text(title)
                Spacer()
                Text(count.formatted()).monospacedDigit().foregroundStyle(UI.textSecondary)
            }
            .font(UI.secondaryFont).fontWeight(selected ? .semibold : .regular)
            .padding(.horizontal, UI.spaceSM).frame(height: 24)
            .background(RoundedRectangle(cornerRadius: UI.controlRadius).fill(selected ? UI.navSelectedFill : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
        .actionTooltip("Show \(title.lowercased()) in recent copies")
    }

    private var recordingNotice: String? {
        guard clipboard.isEnabled else { return "Turn on to keep what you copy and paste it back later." }
        if clipboard.isPaused, let until = clipboard.pausedUntil {
            return until == .distantFuture ? "Copies aren't saved until you resume."
                : "Copies aren't saved until \(until.formatted(date: .omitted, time: .shortened))."
        }
        return nil
    }

    private var footer: String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(clipboard.fileSize), countStyle: .file)
        return "Saved on this Mac only (\(size)), not in Time Machine. Pinned items are always kept."
    }

    private func pauseSelected(_ value: Int) -> Bool {
        guard clipboard.isPaused, let until = clipboard.pausedUntil else { return value == 0 }
        if until == .distantFuture { return value == -1 }
        return false            // a timed pause in progress: none of the presets is "the" state
    }

    private func recentRow(_ item: ClipboardItem) -> some View {
        let isCopied = clipboard.copiedItemId == item.id
        return HStack(spacing: UI.rowSpacing) {
            ZStack {
                RoundedRectangle(cornerRadius: UI.controlRadius).fill(UI.surfaceInset)
                if item.kind == .image || item.kind == .files || item.kind == .color {
                    ClipboardThumb(item: item)
                } else {
                    Image(systemName: item.kind.icon).foregroundStyle(UI.clipboardAccent)
                }
            }
            .frame(width: 32, height: 32)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(ClipboardPopupView.oneLine(String(item.text.prefix(180))))
                    .font(UI.bodyFont).foregroundStyle(UI.textPrimary).lineLimit(1)
                Text(ClipboardPopupView.meta(item, now: Date()))
                    .font(UI.captionFont).foregroundStyle(UI.textSecondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 2) {
                ActionIconButton(
                    id: "clip.\(item.id).pin",
                    symbol: item.isPinned ? "pin.fill" : "pin",
                    label: item.isPinned ? "Unpin item" : "Pin item",
                    tint: item.isPinned ? UI.clipboardAccent : UI.textSecondary,
                    isActive: item.isPinned
                ) {
                    withAnimation(reduceMotion ? nil : UI.Motion.standard) { clipboard.togglePin(item) }
                }
                ActionIconButton(
                    id: "clip.\(item.id).copy",
                    symbol: isCopied ? "checkmark" : "doc.on.doc",
                    label: isCopied ? "Copied" : "Copy to clipboard",
                    tint: isCopied ? UI.lokiGreen : UI.textSecondary,
                    isActive: isCopied
                ) {
                    if clipboard.copy(item, moveToTop: false) { clipboard.markCopied(item) }
                }
                InlineConfirmDeleteButton(
                    id: "clip.\(item.id).delete",
                    symbol: "xmark",
                    tooltip: "Delete item",
                    confirmLabel: "Delete",
                    confirmTooltip: "Delete from clipboard history"
                ) {
                    clipboard.delete(item)
                }
            }
        }
        .interactiveRowHover()
    }

    private func addIgnoredApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.prompt = "Don't save from these"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let id = Bundle(url: url)?.bundleIdentifier { clipboard.ignoreApp(bundleID: id) }
        }
    }

    static func appName(_ bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    static func daysTitle(_ days: Int) -> String {
        switch days {
        case 0: return "Forever"
        case 1: return "1 day"
        default: return "\(days) days"
        }
    }

    /// macOS (15.4+) can block apps from reading the clipboard in the
    /// background; say so when it does, with where to allow it.
    static func accessNote() -> String? {
        guard #available(macOS 15.4, *) else { return nil }
        switch NSPasteboard.general.accessBehavior {
        case .alwaysDeny:
            return "macOS blocks Loki from reading the clipboard, so nothing is saved. Allow it in Privacy & Security › Paste from Other Apps."
        case .ask:
            return "macOS asks each time Loki reads the clipboard. Choose Always Allow in Privacy & Security › Paste from Other Apps."
        default:
            return nil
        }
    }
}
