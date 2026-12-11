import SwiftUI

/// The history popup in the v2 object style: on glass, a sunk search well,
/// and one slip per copy — the chosen one raised on its ledge and showing
/// more of its text.
struct ClipboardPopupView: View {
    @Bindable var model: ClipboardPopupModel
    var onPaste: (ClipboardItem) -> Void

    var body: some View {
        let results = model.results
        let selection = model.selection(in: results) ?? -1
        VStack(alignment: .leading, spacing: UI.spaceSM) {
            PopupSearchWell(query: model.query, count: results.count, placeholder: "Type to search",
                            tint: UI.clipboardAccent, countAccessibilityLabel: "items")
            if results.isEmpty {
                emptyState
            } else {
                PopupListViewport(items: results, selection: selection, openCount: model.openCount,
                                  query: model.query,
                                  reveal: "\(model.rewrite?.text.count ?? -1)-\(model.rewrite?.failed == true)-\(model.confirmingDeleteID != nil)") { index, item in
                    row(item, index: index, selected: index == selection)
                }
            }
            footer(results: results, selection: selection >= 0 ? selection : nil)
        }
        .padding(UI.spaceMD)
        .frame(width: ClipboardPopupController.size.width, height: ClipboardPopupController.size.height, alignment: .top)
        .objectPanelSurface()
        .preferredColorScheme(MainWindowModel.shared.appearance.colorScheme)
    }

    private func row(_ item: ClipboardItem, index: Int, selected: Bool) -> some View {
        Button {
            onPaste(item)
        } label: {
            HStack(alignment: .top, spacing: UI.spaceSM) {
                Text(index < 9 ? "\(index + 1)" : " ")              // ⌘1–9
                    .font(UI.monoFont)
                    .foregroundStyle(UI.textTertiary)
                    .frame(width: 10)
                AppIcon(bundleID: item.sourceBundleID, isRemote: item.sourceAppName == "Other device")
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .top, spacing: 6) {
                        if !selected { ClipboardThumb(item: item) }
                        Text(selected ? Self.expanded(item.text) : Self.oneLine(item.text))
                            .font(UI.bodyFont)
                            .foregroundStyle(UI.textPrimary)
                            .lineLimit(selected ? 4 : 1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        // On the first line, so the tone version and delete confirm below run to the same edge on every row.
                        if item.isPinned {
                            Image(systemName: "pin.fill")
                                .font(UI.overlineFont)
                                .foregroundStyle(UI.clipboardAccent)
                                .accessibilityLabel("Pinned")
                                .padding(.top, 2)
                        }
                    }
                    if selected {
                        ClipboardThumb(item: item, large: true)
                        // Facts about the copy first; the tone version and delete confirm last, as in ⌥P.
                        Text(Self.meta(item, now: Date()))
                            .font(UI.secondaryFont.monospacedDigit())
                            .foregroundStyle(UI.textTertiary)
                        if let rewrite = model.rewrite, rewrite.itemID == item.id {
                            rewriteView(rewrite)
                        }
                        if model.confirmingDeleteID == item.id {
                            PopupDeleteConfirm(question: "Delete this copy?",
                                               deleteTooltip: "Delete this item (⌥⌫)",
                                               cancelTooltip: "Keep this item (Esc)",
                                               onDelete: {
                                                   model.confirmingDeleteID = nil
                                                   // The running rewrite stops itself: it checks it is still the one shown.
                                                   model.rewrite = nil
                                                   ClipboardService.shared.delete(item)
                                                   let remaining = model.results
                                                   model.select(min(index, max(0, remaining.count - 1)), in: remaining)
                                               },
                                               onCancel: { model.confirmingDeleteID = nil })
                        }
                    }
                }
                if !selected {
                    Text(Self.age(item.lastCopiedAt, now: Date()))
                        .font(UI.secondaryFont.monospacedDigit())
                        .foregroundStyle(UI.textTertiary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .objectSlip(isUp: selected)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .actionTooltip(Self.rowTooltip(index: index, selected: selected, copyOnly: model.copyOnly))
        .pointerCursor()
        .accessibilityLabel(Self.spoken(item))
        .accessibilityHint(Self.rowHint(index: index, copyOnly: model.copyOnly))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// The tone version, streaming into a sunk well under the original
    /// (raised once it's ready to paste, like the rephrase card's slip).
    private func rewriteView(_ rewrite: ClipboardPopupModel.Rewrite) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(rewrite.tone.displayTitle)
                .font(UI.captionFont)
                .foregroundStyle(UI.clipboardAccent)
            Group {
                if rewrite.failed {
                    Text(rewrite.failureText ?? Self.rewriteFailed)
                        .foregroundColor(UI.stateError)
                } else if rewrite.text.isEmpty {
                    Text("Rewriting…").foregroundColor(UI.textTertiary)
                } else {
                    Text(rewrite.text).foregroundColor(UI.textPrimary)
                        + Text(rewrite.isDone ? "" : " ▍").foregroundColor(UI.clipboardAccent)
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

    private var emptyState: some View {
        PopupEmptyState(title: model.query.isEmpty ? "Nothing copied yet" : "No matching copies",
                        hint: model.query.isEmpty ? "Copy something and it shows up here" : "Try a different word")
    }

    private func footer(results: [ClipboardItem], selection: Int?) -> some View {
        // No rows, no row keys: only Esc.
        let shownRewrite = model.shownRewrite(in: results, selection: selection)
        return PopupFooter(hints: results.isEmpty ? [] : Self.footerHints(
                        copyOnly: model.copyOnly,
                        canRewrite: model.canRewriteSelection(in: results, selection: selection)
                    ),
                    confirmingDelete: model.confirmingDeleteID != nil,
                    rewriteReady: shownRewrite.map { $0.isDone && !$0.failed } ?? false,
                    rewriting: model.rewrite != nil,
                    copyOnly: model.copyOnly)
    }

    // MARK: - Text (pure, tested)

    static let rewriteFailed = "Couldn't rewrite. Start the engine in Models."
    static let rewriteTooLong = "Too long to rewrite here. Return uses the original."
    static let rewriteTextOnly = "Only text can be rewritten"

    /// The same four keys, in the same order, as the prompts popup. Return is
    /// named for what it will do; Tone only shows for an item that has text.
    nonisolated static func footerHints(copyOnly: Bool, canRewrite: Bool) -> [PopupFooter.Hint] {
        var hints: [PopupFooter.Hint] = [.init(key: "↩", label: copyOnly ? "Copy" : "Paste"), .init(key: "⌘P", label: "Pin")]
        if canRewrite { hints.append(.init(key: "⌥1–4", label: "Tone")) }
        hints.append(.init(key: "⌥⌫", label: "Delete"))
        return hints
    }

    /// The chosen row also names the Return variants the footer has no room for.
    nonisolated static func rowTooltip(index: Int, selected: Bool, copyOnly: Bool) -> String {
        var text = copyOnly ? "Copy this item" : "Paste this item"
        if index < 9 { text += " (⌘\(index + 1))" }
        if selected { text += copyOnly ? " · ⇧↩ plain text" : " · ⇧↩ plain text · ⌥↩ copy only" }
        return text
    }

    nonisolated static func rowHint(index: Int, copyOnly: Bool) -> String {
        let verb = copyOnly ? "Copies" : "Pastes"
        return index < 9 ? "\(verb) it. Command \(index + 1) also \(verb.lowercased()) it." : "\(verb) it."
    }

    /// What VoiceOver says for a row: "Pinned, 2 files, Q3 report.pdf …".
    nonisolated static func spoken(_ item: ClipboardItem) -> String {
        var parts: [String] = []
        if item.isPinned { parts.append("Pinned") }
        switch item.kind {
        case .files: parts.append(item.fileURLs.count == 1 ? "File" : "\(item.fileURLs.count) files")
        case .color: parts.append("Colour")
        case .richText: parts.append("Formatted")
        case .image, .text: break
        }
        parts.append(String(oneLine(item.text).prefix(120)))
        return parts.joined(separator: ", ")
    }

    /// One line for the list: whitespace runs (newlines too) become a space.
    /// Only the first 1,000 characters are laid out (a 200 KB copy shouldn't
    /// cost a frame), and U+FFFC (an attachment mark that hangs CoreText on
    /// macOS 26) is dropped.
    nonisolated static func oneLine(_ text: String) -> String {
        text.prefix(1000).replacingOccurrences(of: "\u{FFFC}", with: "")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The chosen item keeps its line breaks, trimmed at the ends.
    nonisolated static func expanded(_ text: String) -> String {
        String(text.prefix(1000)).replacingOccurrences(of: "\u{FFFC}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// "now", "4m", "3h", "2d", then a date ("12 Oct").
    nonisolated static func age(_ date: Date, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        switch seconds {
        case ..<60: return "now"
        case ..<3600: return "\(Int(seconds / 60))m"
        case ..<86_400: return "\(Int(seconds / 3600))h"
        case ..<(7 * 86_400): return "\(Int(seconds / 86_400))d"
        default:
            let formatter = DateFormatter()
            formatter.setLocalizedDateFormatFromTemplate("d MMM")
            return formatter.string(from: date)
        }
    }

    /// "Safari · 3h · copied 2×" (plus "formatted", or "2 missing" for files).
    nonisolated static func meta(_ item: ClipboardItem, now: Date) -> String {
        var parts: [String] = []
        if let app = item.sourceAppName { parts.append(app) }
        parts.append(age(item.lastCopiedAt, now: now))
        if item.copyCount > 1 { parts.append("copied \(item.copyCount)×") }
        if item.kind == .richText { parts.append("formatted") }
        if item.kind == .files {
            let missing = item.fileURLs.filter { !FileManager.default.fileExists(atPath: $0) }.count
            if missing > 0 { parts.append("\(missing) missing") }
        }
        return parts.joined(separator: " · ")
    }
}

/// The source app's icon (cached), or a phone for Universal Clipboard.
struct AppIcon: View {
    let bundleID: String?
    var isRemote = false
    @MainActor private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 64
        return cache
    }()

    var body: some View {
        Group {
            if isRemote {
                Image(systemName: "iphone").font(.system(size: 11)).foregroundStyle(UI.textTertiary)
            } else if let image = Self.icon(for: bundleID) {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                Color.clear
            }
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }

    @MainActor static func icon(for bundleID: String?) -> NSImage? {
        guard let bundleID else { return nil }
        if let cached = cache.object(forKey: bundleID as NSString) { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        cache.setObject(image, forKey: bundleID as NSString)
        return image
    }
}

/// What a copy looks like besides its text: an image's thumbnail (bigger on
/// the chosen slip), a file's icon, or a colour swatch (also for hex text).
struct ClipboardThumb: View {
    let item: ClipboardItem
    var large = false

    var body: some View {
        switch item.kind {
        case .image:
            if let image = ClipboardService.shared.image(for: item) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: large ? 240 : 32, maxHeight: large ? 120 : 18, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                    .accessibilityHidden(true)
            }
        case .files where !large:
            Image(nsImage: NSWorkspace.shared.icon(forFile: item.fileURLs.first ?? "/"))
                .resizable()
                .frame(width: 16, height: 16)
                .accessibilityHidden(true)
        default:
            if !large, let color = ClipboardContent.hexColor(item.text) {
                Circle()
                    .fill(Color(nsColor: color))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 1))
                    .frame(width: 14, height: 14)
                    .padding(.top, 2)
                    .accessibilityHidden(true)
            }
        }
    }
}
