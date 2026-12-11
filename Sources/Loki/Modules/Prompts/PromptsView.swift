import AppKit
import SwiftUI

/// Prompts page: matches `ClipboardView` and `WritingModuleView` in structure,
/// typography, `.insetWell` fields, and quiet 24pt icon controls.
public struct PromptsView: View {
    @Bindable private var store = PromptStore.shared
    @Bindable private var shortcuts = ShortcutStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedID: UUID?

    public init() {}

    public var body: some View {
        DetailPageScaffold(
            title: "Snippets",
            subtitle: "Saved snippets you can search and paste in any app, on this Mac.",
            tint: UI.promptsAccent,
            trailing: {
                HStack(spacing: UI.spaceMD) {
                    Button("Open snippets") { PromptsPopupController.shared.show() }
                        .buttonStyle(PanelButtonStyle())
                        .disabled(!store.isEnabled)
                        .actionTooltip(store.isEnabled ? "Open snippets popup (\(shortcuts.display(.prompts)))" : "Turn on Snippets to open the popup")
                    ModuleSwitch("Snippets", isOn: $store.isEnabled)
                }
            }
        ) {
            VStack(alignment: .leading, spacing: UI.spaceMD) {
                HStack(alignment: .firstTextBaseline, spacing: UI.spaceMD) {
                    PromptsStack(count: store.prompts.count, tint: UI.promptsAccent, isOn: store.isEnabled, showsCount: false)
                        // Centre the object on the "Snippet library" label row.
                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Snippet library").font(UI.bodyMediumFont)
                        Text("\(store.prompts.count.formatted()) saved").font(UI.leadFont.monospacedDigit())
                    }
                    Spacer()
                    Button { store.openNewPromptEditor() } label: { Label("New snippet", systemImage: "plus") }
                        .buttonStyle(PanelButtonStyle(isPrimary: true))   // the lead's main action is white on every page
                        .actionTooltip("Create a saved snippet")
                }
                SearchFieldWell(
                    "Search saved snippets…",
                    text: $store.searchQuery,
                    clearID: "prompts.search.clear",
                    surface: .inset
                )
                .frame(height: 36)
                if !store.isEnabled {
                    Text("Turn on Snippets to paste your saved snippets at the caret.").font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
                }
                if !store.isEditorOpen, let message = store.persistenceMessage {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(UI.secondaryFont)
                        .foregroundStyle(UI.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .moduleLead()

            library
            options
        }
        .onChange(of: selectedID) { ActionFeedbackStore.shared.cancelConfirm() }
        .sheet(isPresented: $store.isEditorOpen, onDismiss: store.cancelEditor) {
            editor.frame(width: 420).padding(UI.spaceXL).focusEffectDisabled()
        }
    }

    private var library: some View {
        let items = store.filteredPrompts
        let selected = items.first { $0.id == selectedID } ?? items.first
        return ModuleSection("Browse snippets", symbol: "books.vertical") {
            HStack(alignment: .top, spacing: UI.spaceLG) {
                VStack(alignment: .leading, spacing: UI.spaceSM) {
                    LokiDropdownPill("\(store.selectedCategory) · \(items.count.formatted())") {
                        ForEach(PromptStore.filterCategories, id: \.self) { category in
                            Button { store.selectedCategory = category } label: {
                                Label(category, systemImage: SavedPrompt.icon(for: category))
                            }
                        }
                    }
                    .actionTooltip("Choose a collection")
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(items) { prompt in
                                let isSelected = selected?.id == prompt.id
                                Button { selectedID = prompt.id } label: {
                                    HStack(spacing: UI.spaceSM) {
                                        Image(systemName: SavedPrompt.icon(for: prompt.category))
                                            .frame(width: 16).foregroundStyle(UI.promptsAccent)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(prompt.title).font(UI.bodyMediumFont).lineLimit(1).truncationMode(.tail)
                                            Text(prompt.keyword.isEmpty ? prompt.category : "\(prompt.category) · \(prompt.keyword) ⌥⇥")
                                                .font(UI.captionFont).foregroundStyle(UI.textSecondary).lineLimit(1)
                                        }
                                        Spacer(minLength: 0)
                                        if prompt.isPinned {
                                            Image(systemName: "pin.fill").font(UI.captionFont).foregroundStyle(UI.promptsAccent)
                                        }
                                    }
                                    .padding(UI.spaceSM).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(RoundedRectangle(cornerRadius: UI.controlRadius).fill(isSelected ? UI.navSelectedFill : .clear))
                                    .contentShape(Rectangle())
                                    .animation(reduceMotion ? nil : UI.Motion.quick, value: isSelected)
                                }
                                .buttonStyle(ScalePressButtonStyle()).accessibilityAddTraits(isSelected ? .isSelected : [])
                                .interactiveRowHover(horizontalInset: 0, verticalInset: 0)
                                .actionTooltip("Preview \(prompt.title)")
                            }
                        }
                    }
                    .frame(height: min(360, CGFloat(items.count) * 54))
                }
                .frame(width: 240, alignment: .leading)
                Divider()
                if let selected {
                    promptPreview(selected).id(selected.id)
                } else {
                    VStack(alignment: .leading, spacing: UI.spaceMD) {
                        Text(store.prompts.isEmpty ? "No saved snippets" : "No matching snippets").font(UI.cardTitleFont)
                        if store.prompts.isEmpty {
                            Text("Choose New snippet to start your library.").font(UI.secondaryFont)
                        } else {
                            Button("Clear filter") {
                                store.searchQuery = ""
                                store.selectedCategory = "All"
                            }
                            .buttonStyle(PanelButtonStyle()).actionTooltip("Clear search and category")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var options: some View {
        ModuleDisclosure("Library settings", symbol: "slider.horizontal.3", summary: shortcuts.display(.prompts)) {
            VStack(alignment: .leading, spacing: UI.rowSpacing) {
                IconRow(
                    icon: "command",
                    label: "Open snippets popup shortcut",
                    info: "Global shortcut to open the Snippets popup at your caret."
                ) {
                    ShortcutRecorder(action: .prompts)
                }
                PanelDivider(inset: UI.rowLabelInset)
                IconRow(
                    icon: "arrow.counterclockwise",
                    label: "Starter snippets",
                    info: "Restores any built-in starter snippets you removed without touching your own snippets."
                ) {
                    Button("Restore") {
                        _ = withAnimation(reduceMotion ? nil : UI.Motion.standard) {
                            store.restoreStarterPrompts()
                        }
                    }
                    .buttonStyle(PanelButtonStyle())
                    .actionTooltip("Restore built-in starter snippets")
                }
            }
        }
    }

    var editor: some View {
        VStack(alignment: .leading, spacing: UI.spaceMD) {
            Text(store.editingPromptID == nil ? "New snippet" : "Edit snippet")
                .font(UI.pageTitleFont).accessibilityAddTraits(.isHeader)
            HStack(spacing: 8) {
                TextField("Title", text: $store.draftTitle)
                    .textFieldStyle(.plain)
                    .font(UI.bodyFont)
                    .foregroundStyle(UI.textPrimary)
                    .padding(.horizontal, UI.spaceMD)
                    .padding(.vertical, UI.spaceSM)
                    .insetWell()

                TextField("Short code", text: $store.draftKeyword)
                    .textFieldStyle(.plain)
                    .font(UI.monoFont)
                    .foregroundStyle(UI.textPrimary)
                    .padding(.horizontal, UI.spaceMD)
                    .padding(.vertical, UI.spaceSM)
                    .frame(width: 120)
                    .insetWell()
                    .actionTooltip("Type this code, then press ⌥Tab, to put the full text in its place")

                LokiDropdownPill(store.draftCategory) {
                    ForEach(SavedPrompt.categories, id: \.self) { category in
                        Button {
                            store.draftCategory = category
                        } label: {
                            Label(category, systemImage: SavedPrompt.icon(for: category))
                        }
                    }
                }
                .actionTooltip("Choose snippet category")
            }

            TextField("Snippet text…", text: $store.draftContent, axis: .vertical)
                .textFieldStyle(.plain)
                .font(UI.bodyFont)
                .foregroundStyle(UI.textPrimary)
                .lineLimit(5...10)
                .padding(.horizontal, UI.spaceMD)
                .padding(.vertical, UI.spaceSM)
                .insetWell()

            if let message = store.draftErrorMessage {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(UI.secondaryFont)
                    .foregroundStyle(UI.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Spacer()

                Button("Cancel") { store.cancelEditor() }
                    .buttonStyle(PanelButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .actionTooltip("Cancel editing")

                let canSaveDraft = !store.draftContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                Button(store.editingPromptID == nil ? "Add" : "Save") {
                    _ = withAnimation(reduceMotion ? nil : UI.Motion.quick) {
                        store.saveDraft()
                    }
                }
                .buttonStyle(PanelButtonStyle(isPrimary: true))
                .disabled(!canSaveDraft)
                .keyboardShortcut(.return, modifiers: .command)
                .actionTooltip(store.editingPromptID == nil ? "Save new snippet" : "Save changes", enabled: canSaveDraft)
            }
        }
    }

    private func promptPreview(_ prompt: SavedPrompt) -> some View {
        let isCopied = store.copiedPromptID == prompt.id
        return VStack(alignment: .leading, spacing: UI.spaceMD) {
            HStack(spacing: 6) {
                Label(prompt.category, systemImage: SavedPrompt.icon(for: prompt.category))
                Spacer()
                Text(prompt.updatedAt, format: .dateTime.month(.abbreviated).day())
                    .monospacedDigit()
                    .accessibilityLabel("Updated \(prompt.updatedAt.formatted(date: .abbreviated, time: .omitted))")
            }
            .font(UI.captionFont).foregroundStyle(UI.textSecondary)
            Text(prompt.title).font(UI.titleFont).fixedSize(horizontal: false, vertical: true)
            let contentText = Text(verbatim: prompt.content)
                .font(UI.bodyFont).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            // Short prompts take their own height (no dead band above Copy prompt);
            // long ones scroll inside a fixed 240 pt box.
            // ponytail: decided by length, not measured; measure the text if 600 chars proves a poor cut-off.
            if prompt.content.count < 600 {
                contentText.fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView { contentText }.frame(height: 240)
            }
            HStack(spacing: UI.spaceSM) {
                Button { store.copyToClipboard(prompt) } label: {
                    Label(isCopied ? "Copied" : "Copy snippet", systemImage: isCopied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(PanelButtonStyle(isPrimary: true)).actionTooltip("Copy the full snippet")
                Spacer(minLength: UI.spaceXS)
                HStack(spacing: 2) {
                    ActionIconButton(
                        id: "prompt.\(prompt.id).pin",
                        symbol: prompt.isPinned ? "pin.fill" : "pin",
                        label: prompt.isPinned ? "Unpin snippet" : "Pin to top",
                        tint: prompt.isPinned ? UI.promptsAccent : UI.textSecondary,
                        isActive: prompt.isPinned
                    ) {
                        _ = withAnimation(reduceMotion ? nil : UI.Motion.standard) { store.togglePin(id: prompt.id) }
                    }
                    ActionIconButton(
                        id: "prompt.\(prompt.id).edit",
                        symbol: "pencil",
                        label: "Edit snippet"
                    ) {
                        store.openEditEditor(for: prompt)
                    }
                    let shortTitle = prompt.title.count > 36 ? String(prompt.title.prefix(36)) + "…" : prompt.title
                    InlineConfirmDeleteButton(
                        id: "prompt.\(prompt.id).delete",
                        symbol: "xmark",
                        tooltip: "Delete snippet",
                        confirmLabel: "Delete",
                        confirmTooltip: "Delete \"\(shortTitle)\""
                    ) {
                        store.delete(id: prompt.id)
                    }
                }
            }
        }
        .padding(UI.spaceMD)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .tileSurface()
    }
}
