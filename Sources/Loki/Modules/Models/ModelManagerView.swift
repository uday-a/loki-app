import SwiftUI

public struct ModelManagerView: View {
    @Bindable var modelManager = ModelManager.shared
    private var engine = EngineStatus.shared
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init() {}

    public var body: some View {
        DetailPageScaffold(
            title: "Models",
            subtitle: "Choose the models that rewrite your writing and turn your speech into text on this Mac.",
            tint: UI.modelsAccent,
            trailing: {
                Button {
                    modelManager.openCacheDirectory()
                } label: {
                    Label("Open cache", systemImage: "folder")
                }
                .buttonStyle(PanelButtonStyle())
                .actionTooltip("Reveal downloaded model weights in Finder")
            }
        ) {
            let installed = modelManager.availableModels.filter { modelManager.isDownloaded($0) }
            let isApple = modelManager.activeModelId == ModelInfo.appleIntelligenceId
            let appleAvailable = isApple && ModelManager.isAppleIntelligenceAvailable
            let state = isApple ? (appleAvailable ? "Ready" : "Unavailable") : engine.stateWord
            let stateColor = isApple ? (appleAvailable ? UI.lokiGreen : UI.stateError)
                : (engine.isProblem ? UI.stateError : engine.isOnline ? UI.lokiGreen : UI.textTertiary)

            VStack(alignment: .leading, spacing: UI.spaceMD) {
                HStack(spacing: UI.spaceMD) {
                    if let active = engine.activeModelInfo {
                        ModelProviderBadge(model: active, isActive: true, size: 52)
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Configured model").font(UI.bodyMediumFont)
                        Text(engine.shortModelName).font(UI.leadFont)
                    }
                    Spacer(minLength: UI.spaceSM)
                    Text(state).font(UI.bodyMediumFont).foregroundStyle(stateColor)
                }
                if let active = engine.activeModelInfo {
                    HStack(spacing: UI.spaceLG) {
                        Label(active.sizeDisplay, systemImage: "internaldrive")
                        Label(active.ramRequired, systemImage: "memorychip")
                    }
                    .font(UI.secondaryFont.monospacedDigit()).foregroundStyle(UI.textSecondary)
                }
                HStack(spacing: UI.spaceSM) {
                    if installed.contains(where: { !modelManager.isActive($0) }) {
                        LokiDropdownPill("Switch model") {
                            ForEach(installed) { model in
                                Button(model.name) { modelManager.setActive(model) }
                                    .disabled(modelManager.isActive(model))
                            }
                        }
                        .actionTooltip("Switch to a model available on this Mac")
                    }
                    if isApple {
                        Button("System Settings…") {
                            if let settings = URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension") {
                                openURL(settings)
                            }
                        }
                        .buttonStyle(PanelButtonStyle(isPrimary: !appleAvailable))
                        .actionTooltip("Open Apple Intelligence and Siri settings")
                    } else {
                        Button("Restart engine") {
                            MLXServerController.shared.restart(modelId: modelManager.activeModelId)
                            Task { await engine.refresh() }
                        }
                        .buttonStyle(PanelButtonStyle(isPrimary: engine.isProblem))
                        .actionTooltip("Restart the local model engine")
                    }
                }
                if isApple && !appleAvailable {
                    Text("Check Apple Intelligence availability in System Settings, or choose a downloaded model.")
                        .font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
                } else if !isApple && (!engine.isOnline || engine.isWaking) {
                    Text(engine.detailText).font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .moduleLead()

            modelComparison

            speechModels

            ModuleDisclosure("Memory settings", symbol: "memorychip",
                             summary: modelManager.sleepsWhenUnused
                                 ? "Free after \(ModelManager.idleTimeoutTitle(modelManager.idleTimeout))" : "Keep loaded") {
                VStack(alignment: .leading, spacing: UI.rowSpacing) {
                    IconRow(icon: "moon.zzz", label: "Free memory when unused",
                            info: "On: the model loads when you start typing and frees about 2 GB once it has been unused for the time below. The first rewrite after a break waits a few seconds. Off: it loads when Loki opens and stays loaded, so rewrites never wait.") {
                        ModuleSwitch("Free memory when unused", isOn: $modelManager.sleepsWhenUnused)
                    }
                    if modelManager.sleepsWhenUnused {
                        PanelDivider(inset: UI.rowLabelInset)
                        IconRow(icon: "timer", label: "Free after",
                                info: "How long the writing model can sit unused before its memory is freed. Shorter frees memory sooner; the first rewrite after it wakes takes a few seconds.") {
                            ChoicePills(ModelManager.idleTimeoutChoices.map(IdleChoice.init), title: { ModelManager.idleTimeoutTitle($0.seconds) },
                                        isSelected: { $0.seconds == modelManager.idleTimeout },
                                        select: { modelManager.idleTimeout = $0.seconds },
                                        tooltip: { "Free the model's memory after \(ModelManager.idleTimeoutSpoken($0.seconds)) unused" },
                                        accessibilityTitle: { ModelManager.idleTimeoutSpoken($0.seconds) })
                        }
                    }
                }
            }
        }
        .task(id: modelManager.activeModelId) { await engine.refresh() }
    }

    private var modelComparison: some View {
        ModuleSection("Writing models", symbol: "text.cursor") {
            VStack(alignment: .leading, spacing: UI.spaceSM) {
                columnHeader
                ForEach(modelManager.availableModels) { model in
                    modelRow(for: model)
                    if model.id != modelManager.availableModels.last?.id { PanelDivider() }
                }
            }
        }
    }

    private var columnHeader: some View {
        VStack(alignment: .leading, spacing: UI.spaceSM) {
            HStack(spacing: UI.spaceMD) {
                Text("Model").frame(maxWidth: .infinity, alignment: .leading)
                Text("Storage").frame(width: 110, alignment: .leading)
                Text("Memory").frame(width: 96, alignment: .leading)
            }
            .font(UI.captionFont).foregroundStyle(UI.textSecondary)
            PanelDivider()
        }
    }

    /// Which model turns dictation into text (Voice).
    private var speechModels: some View {
        let stt = SpeechToTextService.shared
        let store = SpeechModelStore.shared
        // A chosen model whose files are gone dictates with Apple speech.
        let inUse = store.downloaded.contains(stt.speechModel) ? stt.speechModel : .apple
        return ModuleSection("Speech models", symbol: "waveform") {
            VStack(alignment: .leading, spacing: UI.spaceSM) {
                columnHeader
                ForEach(SpeechModel.listed) { model in
                    speechRow(symbol: model == .apple ? "apple.logo" : "waveform", name: model.name, detail: model.detail,
                              storage: model.storage, memory: model == .apple ? "System shared" : "Not reported", isActive: model == inUse) {
                        speechActions(for: model, store: store, isActive: model == inUse) { stt.speechModel = model }
                    }
                    if let error = store.errors[model] {
                        Text(error).font(UI.captionFont).foregroundStyle(.orange).padding(.leading, 32 + UI.spaceMD)
                    }
                    if model != SpeechModel.listed.last { PanelDivider() }
                }
            }
        }
    }

    @ViewBuilder
    private func speechActions(for model: SpeechModel, store: SpeechModelStore, isActive: Bool, use: @escaping () -> Void) -> some View {
        if let progress = store.progress[model] {
            ProgressView(value: progress).progressViewStyle(.linear).frame(width: 140)
            Text("\(Int(progress * 100))%").font(UI.captionFont.monospacedDigit()).foregroundStyle(UI.textSecondary)
            ActionIconButton(id: "speech.\(model.rawValue).cancel", symbol: "xmark.circle.fill",
                             label: "Cancel download", isDestructive: true) { store.cancelDownload(model) }
        } else if !store.downloaded.contains(model) {
            Button { store.download(model) } label: { Label("Download", systemImage: "arrow.down.circle") }
                .buttonStyle(PanelButtonStyle())
                .actionTooltip("Download \(model.name) (\(model.storage))")
        } else {
            if !isActive {
                Button("Use", action: use)
                    .buttonStyle(PanelButtonStyle())
                    .actionTooltip("Dictate with \(model.name)")
            }
            if model != .apple {
                InlineConfirmDeleteButton(id: "speech.\(model.rawValue).delete", symbol: "trash",
                                          tooltip: "Delete the model from disk",
                                          confirmLabel: "Delete \(model.storage)") { store.delete(model) }
            }
        }
    }
    private func speechRow<Actions: View>(symbol: String, name: String, detail: String, storage: String, memory: String, isActive: Bool,
                                          @ViewBuilder actions: () -> Actions) -> some View {
        VStack(alignment: .leading, spacing: UI.spaceSM) {
            HStack(alignment: .top, spacing: UI.spaceMD) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(UI.textPrimary)
                    .frame(width: 32, height: 32)
                    .background(UI.surfaceRaised, in: RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous).stroke(UI.overlayBorder, lineWidth: 1))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(UI.cardTitleFont)
                    Text(detail).font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(storage).frame(width: 110, alignment: .leading)
                Text(memory).frame(width: 96, alignment: .leading)
            }
            .font(UI.secondaryFont.monospacedDigit())
            HStack(spacing: UI.spaceSM) {
                if isActive {
                    Label("In use", systemImage: "checkmark")
                        .font(UI.bodyMediumFont)
                        .foregroundStyle(UI.lokiGreen)
                }
                actions()
            }
            .padding(.leading, 32 + UI.spaceMD)
        }
        .padding(.vertical, UI.spaceXS)
    }

    private func modelRow(for model: ModelInfo) -> some View {
        let isDownloaded = modelManager.isDownloaded(model)
        let isActive = modelManager.isActive(model)
        let isDownloading = modelManager.downloadingModelIds[model.id] != nil
        let progress = modelManager.downloadingModelIds[model.id] ?? 0
        let statusText = modelManager.downloadStatusText[model.id] ?? ""

        return VStack(alignment: .leading, spacing: UI.spaceSM) {
            HStack(alignment: .top, spacing: UI.spaceMD) {
                ModelProviderBadge(model: model, isActive: isActive, size: 32)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.name).font(UI.cardTitleFont)
                    Text(model.description).font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(model.sizeDisplay).frame(width: 110, alignment: .leading)
                Text(model.ramRequired).frame(width: 96, alignment: .leading)
            }
            .font(UI.secondaryFont.monospacedDigit())
            HStack(spacing: UI.spaceSM) {
                if isDownloading {
                    HStack(spacing: UI.spaceSM) {
                        ProgressView()
                            .controlSize(.small)
                        ActionIconButton(
                            id: "model.\(model.id).cancel",
                            symbol: "xmark.circle.fill",
                            label: "Cancel download",
                            isDestructive: true
                        ) {
                            modelManager.cancelDownload(model)
                        }
                    }
                } else if isDownloaded {
                    HStack(spacing: UI.spaceSM) {
                        if isActive {
                            Label("In use", systemImage: "checkmark")
                                .font(UI.bodyMediumFont)
                                .foregroundStyle(UI.lokiGreen)
                                .transition(.opacity.combined(with: .scale(scale: 0.95)))
                        } else {
                            Button("Use") {
                                withAnimation(reduceMotion ? nil : UI.Motion.standard) {
                                    modelManager.setActive(model)
                                }
                            }
                            .buttonStyle(PanelButtonStyle())
                            .actionTooltip("Switch active local model to \(model.name)")
                        }

                        if !model.isBuiltInAppleModel {
                            InlineConfirmDeleteButton(
                                id: "model.\(model.id).delete",
                                symbol: "trash",
                                tooltip: "Delete cached weights from disk",
                                confirmLabel: "Delete \(model.sizeDisplay)"
                            ) {
                                withAnimation(reduceMotion ? nil : UI.Motion.standard) {
                                    modelManager.deleteModel(model)
                                }
                            }
                        }
                    }
                    .animation(reduceMotion ? nil : UI.Motion.standard, value: isActive)
                } else if model.isBuiltInAppleModel {
                    Text("Unavailable on this Mac")
                        .font(UI.captionFont)
                        .foregroundStyle(UI.textMuted)
                } else {
                    Button {
                        modelManager.downloadModel(model)
                    } label: {
                        Label("Download", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(PanelButtonStyle())
                    .actionTooltip("Download \(model.name) (\(model.sizeDisplay))")
                }
            }
            .padding(.leading, 32 + UI.spaceMD)
            if isDownloading {
                VStack(alignment: .leading, spacing: UI.spaceXS) {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                    Text(statusText.isEmpty ? "Downloading…" : statusText)
                        .font(UI.captionFont.monospacedDigit())
                        .foregroundStyle(UI.textSecondary)
                }
            } else if !statusText.isEmpty {
                Text(statusText)
                    .font(UI.captionFont)
                    .foregroundStyle(.orange)
            }

        }
        .padding(.vertical, UI.spaceXS)
    }
}

/// One "Free after" option on the Models page.
private struct IdleChoice: Identifiable {
    let seconds: TimeInterval
    var id: TimeInterval { seconds }
}
