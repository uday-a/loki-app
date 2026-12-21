import SwiftUI

/// Floating Prompts popup in the object style: frosted glass panel, sunk
/// search well, and one tactile slip per saved prompt.
struct PromptsPopupView: View {
    @Bindable var model: PromptsPopupModel
    var onPaste: (SavedPrompt) -> Void

    var body: some View {
        let results = model.results
        VStack(alignment: .leading, spacing: UI.spaceSM) {
            PopupSearchWell(query: model.query, count: results.count, placeholder: "Type to search",
                            tint: UI.promptsAccent, countAccessibilityLabel: "prompts")
            if results.isEmpty {
                emptyState
            } else {
                PopupListViewport(items: results, selection: model.selection, openCount: model.openCount,
                                  query: model.query, reveal: reveal) { index, item in
                    row(item, index: index, selected: index == model.selection)
                }
            }
            footer
        }
        .padding(UI.spaceMD)
        .frame(width: PromptsPopupController.size.width, height: PromptsPopupController.size.height, alignment: .top)
        .objectPanelSurface()
        .preferredColorScheme(MainWindowModel.shared.appearance.colorScheme)
    }

    /// Changes whenever the chosen slip grows (delete confirm, tone version
    /// streaming in), so the list scrolls it back into view.
    private var reveal: String {
        let rewrite = model.rewrite.map { "\($0.id)·\($0.text.count)·\($0.isDone)" } ?? ""
        return "\(model.confirmingDeleteID?.uuidString ?? "")·\(rewrite)"
    }

    private func row(_ item: SavedPrompt, index: Int, selected: Bool) -> some View {
        Button {
            onPaste(item)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Text(index < 9 ? "\(index + 1)" : " ")
                    .font(UI.monoFont)
                    .foregroundStyle(UI.textTertiary)
                    .frame(width: 10)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(item.title)
                            .font(UI.bodyMediumFont)
                            .foregroundStyle(UI.textPrimary)
                            .lineLimit(1)
                        Spacer()
                        if item.isPinned {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(UI.promptsAccent)
                                .accessibilityLabel("Pinned")
                        }
                        HStack(spacing: 3) {
                            Image(systemName: SavedPrompt.icon(for: item.category))
                                .font(.system(size: 9, weight: .medium))
                            Text(item.category)
                                .font(UI.secondaryFont)
                        }
                        .foregroundStyle(UI.textTertiary)
                    }
                    Text(selected ? ClipboardPopupView.expanded(item.content) : ClipboardPopupView.oneLine(item.content))
                        .font(UI.secondaryFont)
                        .foregroundStyle(UI.textSecondary)
                        .lineLimit(selected ? 4 : 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if selected, let rewrite = model.rewrite, rewrite.itemID == item.id {
                        PopupRewriteSlip(rewrite: rewrite, accent: UI.promptsAccent)
                    }
                    if selected, model.confirmingDeleteID == item.id {
                        PopupDeleteConfirm(question: "Delete this snippet?",
                                           deleteTooltip: "Delete this snippet (⌥⌫)",
                                           cancelTooltip: "Keep this snippet (Esc)",
                                           onDelete: { PromptsPopupController.shared.confirmDelete(id: item.id) },
                                           onCancel: { model.confirmingDeleteID = nil })
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .objectSlip(isUp: selected)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .actionTooltip(index < 9 ? "Paste this snippet (⌘\(index + 1))" : "Paste this snippet")
        .accessibilityLabel(Self.spoken(item))
        .accessibilityHint(index < 9 ? "Pastes it. Command \(index + 1) also pastes it." : "Pastes it.")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var emptyState: some View {
        PopupEmptyState(title: model.query.isEmpty ? "No saved snippets yet" : "No matching snippets",
                        hint: model.query.isEmpty ? "Add snippets in Loki · Snippets" : "Try a different word")
    }

    private var footer: some View {
        // The same four as the clipboard popup, in the same order (⌥↩ copy is in the row tooltip).
        PopupFooter(hints: model.results.isEmpty ? [] : [.init(key: "↩", label: "Paste"), .init(key: "⌘P", label: "Pin"),
                            .init(key: "⌥1–4", label: "Tone"), .init(key: "⌥⌫", label: "Delete")],
                    confirmingDelete: model.confirmingDeleteID != nil,
                    rewriteReady: model.rewrite.map { $0.isDone && !$0.failed } ?? false,
                    rewriting: model.rewrite != nil)
    }


    static let rewriteFailed = PopupToneRewrite.failedMessage

    nonisolated static func spoken(_ item: SavedPrompt) -> String {
        var parts: [String] = []
        if item.isPinned { parts.append("Pinned") }
        parts.append(item.title)
        parts.append(item.category)
        parts.append(String(item.content.prefix(120)))
        return parts.joined(separator: ", ")
    }
}
