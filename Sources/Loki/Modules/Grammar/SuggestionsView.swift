import SwiftUI

/// The rephrase card in the v2 object style (design system §0): on glass, a
/// tone track whose raised key slides to the chosen tone, the original in a
/// sunk well, and the suggestion as a slip that sits up on its ledge only
/// once it's ready to apply.
public struct SuggestionsView: View {
    @Bindable var viewModel: SuggestionsViewModel
    @Bindable var modelManager = ModelManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsSpelling = false
    @State private var expandedSpelling: NSRange?

    public init(viewModel: SuggestionsViewModel) {
        self.viewModel = viewModel
    }

    private var activeModelName: String {
        if let model = ModelInfo.catalog.first(where: { $0.id == modelManager.activeModelId }) {
            return model.name
        }
        return (modelManager.activeModelId as NSString).lastPathComponent
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 1. Header: tone track + Settings/Close
            HStack(spacing: 6) {
                toneTrack
                    .padding(.trailing, 4)

                Button {
                    viewModel.dismiss()
                    AppDelegate.shared?.openMainWindow(section: .settings)
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(UI.textSecondary)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(UI.insetFill))
                }
                .buttonStyle(ScalePressButtonStyle())
                .actionTooltip("Open Loki Settings")
                .accessibilityLabel("Open Loki Settings")

                Button {
                    viewModel.dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(UI.textSecondary)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(UI.insetFill))
                }
                .buttonStyle(ScalePressButtonStyle())
                .actionTooltip("Close (Esc)")
                .accessibilityLabel("Close rephrase card")
            }

            // 2. Original: always editable. With a caret target it starts as
            // the selected text or sentence; clicking in gives the card focus
            // (presenting it never does), and Return regenerates.
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 6) {
                    Text("Original")
                        .font(UI.captionFont)
                        .foregroundColor(UI.textSecondary)

                    Spacer()

                    if let spelling = viewModel.spelling, spelling.target.text == viewModel.originalText {
                        Button {
                            showsSpelling.toggle()
                            expandedSpelling = spelling.choices.count == 1 ? spelling.choices[0].id : nil
                        } label: {
                            Label(spelling.choices.contains { $0.ruleKind != nil } ? "Fixes" : "Spelling", systemImage: showsSpelling ? "chevron.up" : "chevron.down")
                                .font(UI.captionFont)
                                .foregroundStyle(UI.writingAccent)
                        }
                        .buttonStyle(.plain)
                        .accessibilityValue(showsSpelling ? "Expanded" : "Collapsed")
                        .actionTooltip("Choose a fix for one word or phrase")
                    }
                    if viewModel.isSuggestionStale || (viewModel.generatedText.isEmpty && !viewModel.isLoading
                        && !viewModel.originalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                        Button {
                            viewModel.submitCustomText()
                        } label: {
                            HStack(spacing: 4) {
                                LokiMark(color: UI.writingAccent)
                                    .frame(width: 12, height: 12)
                                Text(viewModel.isSuggestionStale ? "Update ↩" : "Rephrase ↩")
                                    .lineLimit(1)
                            }
                            .fixedSize(horizontal: true, vertical: false)
                            .font(UI.captionFont)
                            .foregroundColor(UI.writingAccent)
                        }
                        .buttonStyle(ScalePressButtonStyle())
                        .actionTooltip(viewModel.isSuggestionStale ? "Rephrase the edited text (↩)" : "Rephrase this text (↩)")
                    }
                }
                .frame(height: 18)

                TextField("Type or paste text to rephrase, then press Return ↩", text: $viewModel.originalText, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(UI.bodyFont)
                    .foregroundColor(UI.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(minHeight: 38)
                    .insetWell(cornerRadius: UI.controlRadius)     // sunk: the text as it is
                    .lineLimit(3, reservesSpace: true)   // fixed height: the panel is measured once
                    .onSubmit {
                        viewModel.submitCustomText()
                    }
                    .opacity(showsSpelling ? 0 : 1)
                    .accessibilityHidden(showsSpelling)
                    .allowsHitTesting(!showsSpelling)
                    .overlay {
                        if showsSpelling, let spelling = viewModel.spelling {
                            ScrollView {
                                SpellingChoicesView(choices: spelling.choices, expanded: $expandedSpelling, apply: viewModel.applySpelling)
                            }
                        }
                    }
                    .onChange(of: viewModel.originalText) { showsSpelling = false }
            }

            // 3. Generated Suggestion Output Box (Hero Surface)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 6) {
                    Text(viewModel.isSuggestionStale ? "Suggestion · out of date" : "Suggestion")
                        .font(UI.captionFont)
                        .foregroundColor(UI.textSecondary)

                    Spacer()

                    if viewModel.currentToneVersions.count > 1 {
                        versionStepper
                    }
                }
                .frame(height: 18)

                if let error = viewModel.errorMessage {
                    HStack(alignment: .top, spacing: UI.spaceSM) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(UI.stateError)
                            .font(.system(size: 12))
                            .padding(.top, 1)
                        Text(error)
                            .font(UI.secondaryFont)
                            .foregroundColor(UI.textPrimary)
                            .lineLimit(4)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, minHeight: viewModel.suggestionBoxHeight, alignment: .topLeading)
                    .background(
                        RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous)
                            .fill(UI.stateError.opacity(0.10))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous)
                            .stroke(UI.stateError.opacity(0.25), lineWidth: 1)
                    )
                } else {
                    ScrollView {
                        let placeholderText: String = {
                            // Without Apple Intelligence to answer meanwhile, a waking model is a real wait.
                            if viewModel.isLoading && EngineStatus.shared.isWaking && !ModelManager.isAppleIntelligenceAvailable {
                                return "Waking up \(activeModelName) · the first rewrite takes a few seconds…"
                            } else if viewModel.isLoading {
                                return "Rewriting with \(activeModelName)…"
                            } else if viewModel.noChangesSuggested {
                                return "No changes suggested."
                            } else if viewModel.originalText.isEmpty {
                                return "Your rewrite appears here."
                            } else {
                                return "Press Return ↩ to generate."
                            }
                        }()

                        Group {
                            if viewModel.isSuggestionStale {
                                // Out of date until Return: plain secondary text (≈ 7:1), no diff.
                                Text(viewModel.generatedText)
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundColor(UI.textSecondary)
                            } else if !viewModel.isLoading && !viewModel.generatedText.isEmpty && !viewModel.generatedFrom.isEmpty {
                                Text(WordDiff.correctedDiffAttributed(original: viewModel.generatedFrom, corrected: viewModel.generatedText, fontSize: 13.5))
                            } else if viewModel.generatedText.isEmpty {
                                Text(placeholderText)
                                    .font(.system(size: 13.5))
                                    .foregroundColor(UI.textMuted)
                                    // Breathes while waiting for the first token; still otherwise.
                                    .phaseAnimator(viewModel.isLoading && !reduceMotion ? [1.0, 0.45] : [1.0]) { text, opacity in
                                        text.opacity(opacity)
                                    } animation: { _ in .easeInOut(duration: 0.9) }
                            } else {
                                // Still writing: a caret at the end of the stream.
                                (Text(viewModel.generatedText)
                                    + Text(viewModel.isLoading ? " ▍" : "").foregroundColor(UI.writingAccent))
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundColor(UI.textPrimary)
                            }
                        }
                            .lineSpacing(2.5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .padding(10)
                    .frame(height: viewModel.suggestionBoxHeight)
                    .objectSlip(isUp: suggestionReady)
                }
            }

            // 4. Footer Toolbar: Single-Line Actions + Shortcut Hints
            HStack(spacing: 8) {
                let canApply = viewModel.canApply
                Button {
                    viewModel.applyReplacement()
                } label: {
                    HStack(spacing: 5) {
                        Text(viewModel.appliesWhenReady ? "Applying when ready" : "Apply")
                            .font(.system(size: 12, weight: .semibold))
                        Text("⌘↩")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(UI.selectedText.opacity(0.65))
                    }
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(PanelButtonStyle(isPrimary: true))
                .disabled(!canApply)
                .actionTooltip("Replace text in place (⌘↩)", enabled: canApply)

                Button {
                    viewModel.copyGeneratedText()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: viewModel.copiedFeedback ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10.5, weight: .semibold))
                            .contentTransition(.symbolEffect(.replace))
                            .symbolEffect(.bounce, value: viewModel.copiedFeedback && !reduceMotion)
                        Text(viewModel.copiedFeedback ? "Copied" : "Copy")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(UI.panelFill)
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .stroke(UI.controlBorder, lineWidth: 1)
                    )
                    .foregroundStyle(viewModel.copiedFeedback ? UI.writingAccent : UI.textPrimary)
                }
                .buttonStyle(ScalePressButtonStyle())
                .disabled(viewModel.generatedText.isEmpty)
                .actionTooltip("Copy suggestion to clipboard", enabled: !viewModel.generatedText.isEmpty)

                // Fixed 28x28 slot swaps between the reload icon and the loading
                // spinner in-place so loading never causes a layout shift.
                let canRegenerate = !viewModel.originalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !viewModel.isLoading
                Button {
                    viewModel.regenerate()
                } label: {
                    ZStack {
                        if viewModel.isLoading {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(UI.textPrimary)
                        }
                    }
                    .frame(width: 28, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous)
                            .fill(UI.panelFill)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous)
                            .stroke(UI.controlBorder, lineWidth: 1)
                    )
                }
                .buttonStyle(ScalePressButtonStyle())
                .disabled(!canRegenerate)
                .actionTooltip("Regenerate a different version", enabled: canRegenerate)
                .accessibilityLabel("Regenerate a different version")

                Spacer(minLength: 8)

                Button {
                    viewModel.cycleNextTone()
                } label: {
                    // Key, then label: the same order as the ⌥V and ⌥P footers.
                    PopupShortcutHint(key: "⌥⇥", label: "Next tone")
                    .foregroundColor(UI.textSecondary)
                    .font(UI.captionFont)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(ScalePressButtonStyle())
                .actionTooltip("Cycle to next tone (⌥⇥)")

                PopupShortcutHint(key: "Esc", label: "Close")
                .foregroundColor(UI.textSecondary)
                .font(UI.captionFont)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(UI.spaceMD)
        .frame(width: 492)
        .fixedSize(horizontal: false, vertical: true)
        .objectPanelSurface()
        .preferredColorScheme(MainWindowModel.shared.appearance.colorScheme)
    }

    /// Ready to apply: there's a finished suggestion for the current original.
    private var suggestionReady: Bool {
        !viewModel.generatedText.isEmpty && !viewModel.isLoading && !viewModel.isSuggestionStale
    }

    /// Tones as a recessed track with one raised key that slides to the
    /// chosen tone. Equal segments, so the key's place is plain arithmetic.
    private var toneTrack: some View {
        let tones = TonePreset.allCases
        let index = CGFloat(tones.firstIndex(of: viewModel.currentTone) ?? 0)
        return GeometryReader { geo in
            let segment = geo.size.width / CGFloat(tones.count)
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 7, style: .continuous)       // track 9 − 2 pt inset
                    .fill(UI.slipRaised)   // raised like the chosen slip in ⌥V and ⌥P
                    .shadow(color: UI.keyLedge, radius: 1, x: 0, y: 1)   // the key's side
                    .frame(width: segment - 4, height: geo.size.height - 4)
                    .offset(x: index * segment + 2)
                    .animation(reduceMotion ? nil : UI.Motion.standard, value: index)
                HStack(spacing: 0) {
                    ForEach(tones) { tone in
                        let selected = viewModel.currentTone == tone
                        Button {
                            viewModel.selectTone(tone)
                        } label: {
                            Text(tone.displayTitle)
                                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                                .foregroundStyle(selected ? UI.selectedSegmentText : UI.textSecondary)
                                .lineLimit(1)
                                .frame(width: segment, height: geo.size.height)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .pointerCursor()
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .actionTooltip("Rewrite as \(tone.displayTitle)")
                    }
                }
            }
        }
        .frame(height: 30)
        .insetWell(cornerRadius: 9)
    }

    @ViewBuilder
    private var versionStepper: some View {
        HStack(spacing: 4) {
            Button {
                viewModel.showPreviousVersion()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 9.5, weight: .bold))
                    .frame(width: 24, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerCursor(viewModel.canGoPreviousVersion)
            .disabled(!viewModel.canGoPreviousVersion)
            .opacity(viewModel.canGoPreviousVersion ? 0.9 : 0.3)
            .accessibilityLabel("Previous version")
            .actionTooltip("Previous version", enabled: viewModel.canGoPreviousVersion)

            let count = viewModel.currentToneVersions.count
            Group {
                if count <= 8 {           // one dot per version, the shown one lit
                    HStack(spacing: 3) {
                        ForEach(0..<count, id: \.self) { i in
                            Circle()
                                .fill(i == viewModel.currentVersionIndex ? UI.textPrimary : UI.textTertiary.opacity(0.55))   // ≥ 3:1
                                .frame(width: 5, height: 5)
                        }
                    }
                } else {
                    Text("\(viewModel.currentVersionIndex + 1)/\(count)")
                        .font(UI.monoFont)
                        .foregroundColor(UI.textSecondary)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Version \(viewModel.currentVersionIndex + 1) of \(count)")

            Button {
                viewModel.showNextVersion()
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .bold))
                    .frame(width: 24, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerCursor(viewModel.canGoNextVersion)
            .disabled(!viewModel.canGoNextVersion)
            .opacity(viewModel.canGoNextVersion ? 0.9 : 0.3)
            .accessibilityLabel("Next version")
            .actionTooltip("Next version", enabled: viewModel.canGoNextVersion)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 1)
        .background(
            Capsule()
                .fill(UI.panelFill)
        )
        .overlay(
            Capsule()
                .stroke(UI.cardBorder, lineWidth: 1)
        )
        .fixedSize(horizontal: true, vertical: false)
    }
}

