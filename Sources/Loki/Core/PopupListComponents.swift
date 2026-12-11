import SwiftUI

/// The read-only search well used by nonactivating list popups. Keyboard input
/// is owned by the popup controller; this view only renders the query and caret.
struct PopupSearchWell: View {
    let query: String
    let count: Int
    let placeholder: String
    let tint: Color
    let countAccessibilityLabel: String

    var body: some View {
        HStack(spacing: UI.spaceSM) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(UI.textTertiary)
            Group {
                if query.isEmpty {
                    Text(placeholder).foregroundColor(UI.textTertiary)
                } else {
                    Text(query).foregroundColor(UI.textPrimary)
                        + Text("▍").foregroundColor(tint)
                }
            }
            .font(UI.bodyFont)
            .lineLimit(1)
            .truncationMode(.head)
            Spacer(minLength: UI.spaceSM)
            Text("\(count)")
                .font(UI.monoFont)
                .foregroundStyle(UI.textTertiary)
                .accessibilityLabel("\(count) \(countAccessibilityLabel)")
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .insetWell(cornerRadius: UI.controlRadius)
    }
}

/// Shared selection-aware scrolling for popups whose controller owns the
/// keyboard and selection state. Rows remain supplied by each popup.
struct PopupListViewport<Item: Identifiable, Row: View>: View {
    let items: [Item]
    let selection: Int
    let openCount: Int
    let query: String
    /// Changes when the chosen row grows (a rewrite streaming in, a delete
    /// question), so the row is scrolled back into view.
    var reveal: String = ""
    let row: (Int, Item) -> Row
    private static var fade: CGFloat { 12 }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        row(index, item)
                            .id(item.id)
                    }
                }
            }
            // The fade's height is a bottom inset, so a row scrolled into view stops above it.
            .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: Self.fade) }
            // Rows dissolve into the footer instead of being cut by it.
            .mask {
                VStack(spacing: 0) {
                    Rectangle()
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: Self.fade)
                }
            }
            .onChange(of: selection) { _, selection in
                guard items.indices.contains(selection) else { return }
                proxy.scrollTo(items[selection].id)
            }
            .onChange(of: reveal) { _, _ in
                guard items.indices.contains(selection) else { return }
                proxy.scrollTo(items[selection].id)   // no anchor: nothing moves when the row is already in view
            }
        }
        // Recreate only for a fresh query/open state. This resets the native
        // scroll position deterministically without disturbing arrow selection.
        .id("\(openCount)-\(query)")
    }
}

/// A compact key-and-label pair used in floating popup footers and controls.
struct PopupShortcutHint: View {
    let key: String
    let label: String

    static func escapeLabel(confirmingDelete: Bool, rewriting: Bool) -> String {
        if confirmingDelete { return "Cancel" }
        if rewriting { return "Back" }
        return "Close"
    }

    static func escape(confirmingDelete: Bool, rewriting: Bool) -> PopupShortcutHint {
        PopupShortcutHint(key: "Esc", label: escapeLabel(confirmingDelete: confirmingDelete, rewriting: rewriting))
    }

    var body: some View {
        HStack(spacing: 4) {
            Keycap(key)
            Text(label)
        }
        // A key or its label never wraps ("⌥1–" over "4"); a footer drops a hint instead.
        .lineLimit(1)
        .fixedSize()
    }
}

/// What a list popup shows with nothing to list: what happened, then what to do.
struct PopupEmptyState: View {
    let title: String
    let hint: String

    var body: some View {
        VStack(spacing: 6) {
            Text(title)
                .font(UI.bodyMediumFont)
                .foregroundStyle(UI.textSecondary)
            Text(hint)
                .font(UI.captionFont)
                .foregroundStyle(UI.textTertiary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// The second step of a row delete, on the chosen slip: one short question and
/// the two answers. The keys (⌥⌫, Esc) are in the footer while this is up.
struct PopupDeleteConfirm: View {
    let question: String
    let deleteTooltip: String
    let cancelTooltip: String
    let onDelete: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text(question)
                .font(UI.captionFont)
                .foregroundStyle(UI.stateError)
                .lineLimit(1)
            Spacer(minLength: UI.spaceSM)
            Button("Delete", action: onDelete)
                .buttonStyle(PanelButtonStyle(isDestructive: true))
                .actionTooltip(deleteTooltip)
            Button("Cancel", action: onCancel)
                .buttonStyle(PanelButtonStyle())
                .actionTooltip(cancelTooltip)
        }
        .padding(.top, 4)
    }
}

/// The footer of a list popup: the keys that do something right now. While a
/// delete is being confirmed or a rewrite is showing, only those keys are listed.
struct PopupFooter: View {
    struct Hint: Equatable { let key: String; let label: String }
    let hints: [Hint]
    let confirmingDelete: Bool
    let rewriteReady: Bool
    let rewriting: Bool
    /// Return will only copy (there is no app below to paste into).
    var copyOnly = false

    /// Pure, tested: the hints for the current state.
    static func visibleHints(_ hints: [Hint], confirmingDelete: Bool, rewriteReady: Bool, copyOnly: Bool = false) -> [Hint] {
        if confirmingDelete { return [Hint(key: "⌥⌫", label: "Delete")] }
        if rewriteReady { return [Hint(key: "↩", label: copyOnly ? "Copy this version" : "Paste this version")] }
        return hints
    }

    var body: some View {
        HStack(spacing: UI.spaceMD) {
            ForEach(Self.visibleHints(hints, confirmingDelete: confirmingDelete, rewriteReady: rewriteReady, copyOnly: copyOnly), id: \.key) { hint in
                PopupShortcutHint(key: hint.key, label: hint.label)
            }
            Spacer()
            PopupShortcutHint.escape(confirmingDelete: confirmingDelete, rewriting: rewriting)
        }
        .font(UI.captionFont)
        .foregroundStyle(UI.textSecondary)
    }
}
