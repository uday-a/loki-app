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
        .padding(.top, UI.spaceXS)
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

/// ⌥1–4 in a list popup: the chosen text rewritten in a tone by the local model.
struct PopupToneRewrite: Equatable {
    /// This request: a cancelled one can never write into the next.
    let id = UUID()
    let itemID: UUID
    let tone: TonePreset
    var text = ""
    var isDone = false
    var failed = false
    /// Why it failed, when it isn't the engine.
    var failureText: String? = nil

    static let failedMessage = "Couldn't rewrite. Start the engine in Models."
    static let tooLongMessage = "Too long to rewrite here. Return uses the original."
    /// A longer text would come back cut off.
    static let maxCharacters = 4_000

    /// Streams the rewrite of `text` into the popup's one rewrite slot, which
    /// `read` and `write` reach. Returns the task to cancel, or nil when the
    /// text is too long to try.
    @MainActor
    static func run(itemID: UUID, text: String, tone: TonePreset,
                    read: @escaping @MainActor () -> PopupToneRewrite?,
                    write: @escaping @MainActor (PopupToneRewrite) -> Void) -> Task<Void, Never>? {
        var request = PopupToneRewrite(itemID: itemID, tone: tone)
        if text.count > maxCharacters {
            request.failed = true
            request.isDone = true
            request.failureText = tooLongMessage
            write(request)
            PopupPanelHost.announce(tooLongMessage)
            return nil
        }
        write(request)
        PopupPanelHost.announce("Rewriting, \(tone.displayTitle)")
        let language = LanguagePreferences.shared.writingCode
        return Task { @MainActor in
            // Cancelling ends the stream without an error, so every step checks
            // that this request is still the one shown.
            @MainActor func shown() -> PopupToneRewrite? {
                guard !Task.isCancelled, let shown = read(), shown.id == request.id else { return nil }
                return shown
            }
            do {
                for try await token in MLXClient.shared.streamRephrase(text: text, tone: tone, language: language) {
                    guard var rewrite = shown() else { return }
                    rewrite.text += token
                    write(rewrite)
                }
                guard var rewrite = shown() else { return }
                rewrite.text = SuggestionsViewModel.sanitizedGeneratedText(rewrite.text)
                rewrite.failed = rewrite.text.isEmpty
                rewrite.isDone = true
                write(rewrite)
                PopupPanelHost.announce(rewrite.failed ? failedMessage
                                        : "Ready: \(rewrite.text.prefix(300)). Return pastes it, Escape goes back.")
            } catch {
                guard var rewrite = shown() else { return }
                rewrite.failed = true
                rewrite.isDone = true
                write(rewrite)
                PopupPanelHost.announce(failedMessage)
            }
        }
    }
}

/// The tone version, streaming into a sunk well under the original (raised
/// once it's ready to paste, like the rephrase card's slip).
struct PopupRewriteSlip: View {
    let rewrite: PopupToneRewrite
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(rewrite.tone.displayTitle)
                .font(UI.captionFont)
                .foregroundStyle(accent)
            Group {
                if rewrite.failed {
                    Text(rewrite.failureText ?? PopupToneRewrite.failedMessage)
                        .foregroundColor(UI.stateError)
                } else if rewrite.text.isEmpty {
                    Text("Rewriting…").foregroundColor(UI.textTertiary)
                } else {
                    Text(rewrite.text).foregroundColor(UI.textPrimary)
                        + Text(rewrite.isDone ? "" : " ▍").foregroundColor(accent)
                }
            }
            .font(UI.bodyFont)
            .lineLimit(5)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(UI.spaceSM)
        .objectSlip(isUp: rewrite.isDone && !rewrite.failed)
    }
}
