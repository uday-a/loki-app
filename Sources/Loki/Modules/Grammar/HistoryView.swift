import AppKit
import SwiftUI

public struct HistoryView: View {
    @Bindable var store = HistoryStore.shared

    public init() {}

    public var body: some View {
        DetailPageScaffold(
            title: "History",
            subtitle: "Original and converted text from every applied rewrite, newest first.",
            trailing: {
                if !store.records.isEmpty {
                    Button(role: .destructive) {
                        store.isConfirmingClear = true
                    } label: {
                        Label("Clear all…", systemImage: "trash")
                    }
                    .buttonStyle(PanelButtonStyle(isDestructive: true))
                    .actionTooltip("Clear all conversion history")
                }
            }
        ) {
            if let undoMessage = store.lastDeletedMessage, store.lastDeletedSnapshot != nil {
                HStack(spacing: UI.rowSpacing) {
                    Image(systemName: "arrow.uturn.backward.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(UI.accent)
                    Text(undoMessage)
                        .font(UI.bodyMediumFont)
                        .foregroundStyle(UI.textPrimary)
                    Spacer()
                    Button("Undo") {
                        store.undoDelete()
                    }
                    .buttonStyle(PanelButtonStyle())
                    .actionTooltip("Restore deleted records")
                    ActionIconButton(
                        id: "historyview.undo.dismiss",
                        symbol: "xmark",
                        label: "Dismiss undo banner"
                    ) {
                        store.dismissUndoBanner()
                    }
                }
                .padding(UI.rowSpacing)
                .cardSurface()
            }

            if store.records.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 30, weight: .regular))
                        .foregroundStyle(UI.textMuted)
                    Text("No conversions yet")
                        .font(UI.cardTitleFont)
                        .foregroundStyle(UI.textPrimary)
                    Text("Tap \(ShortcutStore.shared.writingGestureKey.label) in any text field, or open the rephrase card to rewrite a sentence. Applied rewrites appear here.")
                        .font(UI.secondaryFont)
                        .foregroundStyle(UI.textSecondary)
                        .multilineTextAlignment(.center)
                        .lineSpacing(2.5)
                        .frame(maxWidth: 420)
                    Button {
                        let caret = AccessibilityService.shared.getCaretContext()
                        FloatingPanelController.shared.show(for: caret)
                    } label: {
                        HStack(spacing: 6) {
                            LokiMark(color: UI.lokiGreen)
                                .frame(width: 14, height: 14)
                            Text("Open rephrase card")
                        }
                    }
                    .buttonStyle(PanelButtonStyle())
                    .actionTooltip("Open the rephrase card at your cursor")
                    .padding(.top, UI.spaceXS)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 52)
            } else {
                SearchFieldWell(
                    "Search rewrites, tones, or apps (e.g. Slack)…",
                    text: $store.searchQuery,
                    clearID: "historyview.search.clear"
                )

                // Tone Distribution Bar (Round 19)
                let toneGroups = Dictionary(grouping: store.records, by: \.tone)
                let segments = toneGroups.keys.sorted().compactMap { toneKey -> SegmentedDistributionBar.Segment? in
                    guard let recs = toneGroups[toneKey], !recs.isEmpty else { return nil }
                    return SegmentedDistributionBar.Segment(
                        id: toneKey,
                        value: Double(recs.count),
                        color: toneColor(for: toneKey),
                        label: toneKey
                    )
                }

                if !segments.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        SegmentedDistributionBar(segments: segments, height: 5)

                        HStack(spacing: 12) {
                            ForEach(segments) { seg in
                                HStack(spacing: 4) {
                                    Circle().fill(seg.color).frame(width: 5, height: 5)
                                    Text("\(seg.label): \(Int(seg.value))")
                                        .font(.system(size: 9))
                                        .foregroundStyle(UI.textTertiary)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: UI.keycapRadius, style: .continuous)
                            .fill(UI.surfaceRaised.opacity(0.35))
                    )
                }

                let displayed = store.filteredRecords
                if displayed.isEmpty {
                    VStack(spacing: 10) {
                        Text("No conversions match \"\(store.searchQuery)\".")
                            .font(UI.bodyFont)
                            .foregroundStyle(UI.textSecondary)
                        Button("Clear search") {
                            store.searchQuery = ""
                        }
                        .buttonStyle(PanelButtonStyle())
                        .actionTooltip("Clear the history search")
                    }
                    .padding(.vertical, 32)
                    .frame(maxWidth: .infinity, alignment: .center)
                } else {
                    LazyVStack(spacing: UI.rowSpacing) {
                        ForEach(displayed) { record in
                            recordRow(record)
                        }
                    }
                }
            }

            HStack(spacing: UI.rowSpacing) {
                Text("\(store.records.count) conversion\(store.records.count == 1 ? "" : "s") saved locally")
                    .monospacedDigit()
                Spacer()
                Text("Stored in Application Support/Loki/history.json")
            }
            .font(UI.secondaryFont)
            .foregroundStyle(UI.textSecondary)
        }
        .alert("Clear conversion history?", isPresented: $store.isConfirmingClear) {
            Button("Clear history", role: .destructive) { store.clear() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes all \(store.records.count) saved conversion records. You can undo it right after clearing.")
        }
    }

    @ViewBuilder
    private func recordRow(_ record: ConversionRecord) -> some View {
        let isCopied = store.copiedRecordId == record.id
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
                        id: "historyview.\(record.id).copy",
                        symbol: isCopied ? "checkmark" : "doc.on.doc",
                        label: isCopied ? "Copied" : "Copy converted text",
                        tint: isCopied ? UI.lokiGreen : UI.textSecondary,
                        isActive: isCopied
                    ) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(record.convertedText, forType: .string)
                        store.copyRecord(record)
                    }

                    InlineConfirmDeleteButton(
                        id: "historyview.\(record.id).delete",
                        symbol: "trash",
                        tooltip: "Delete record",
                        confirmLabel: "Delete",
                        confirmTooltip: "Delete conversion record"
                    ) {
                        store.remove(record)
                    }
                }
            }

            PanelDivider()

            VStack(alignment: .leading, spacing: UI.spaceSM) {
                Text(WordDiff.originalDiffAttributed(original: record.originalText, corrected: record.convertedText, fontSize: 12))
                    .lineSpacing(2.5)
                    .lineLimit(3)

                HStack(alignment: .top, spacing: UI.spaceSM) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(UI.accent)
                        .frame(width: 2.5)
                        .padding(.vertical, 2)
                    Text(WordDiff.correctedDiffAttributed(original: record.originalText, corrected: record.convertedText, fontSize: 13))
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

    private func toneColor(for tone: String) -> Color {
        let t = tone.lowercased()
        if t.contains("prof") { return UI.writingAccent }
        if t.contains("cas") { return .orange }
        if t.contains("conc") { return .teal }
        if t.contains("acad") { return .purple }
        if t.contains("friend") { return .green }
        if t.contains("fix") || t.contains("quick") { return .pink }
        return UI.statsAccent
    }
}
