import AppKit
import AVFoundation
import SwiftUI

public struct SpeechToTextView: View {
    @Bindable private var stt = SpeechToTextService.shared
    @Bindable private var languages = LanguagePreferences.shared
    @Bindable private var shortcuts = ShortcutStore.shared
    @Bindable private var learned = LearnedWords.shared
    @State private var isConfirmingForgetAll = false
    @State private var microphones = MicrophoneCapture.connected()
    @AppStorage(ActivityLog.enabledKey) private var logEnabled = false
    @State private var logStats = ActivityLog.stats()
    @State private var isConfirmingClearLog = false
    @State private var showsAllReplacements = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var engine = EngineStatus.shared

    public init() {}

    private var statusDetail: String {
        let activeToggle = shortcuts.activeCombo(.dictation)?.display
        let hasGesture = shortcuts.rightOptionEnabled && shortcuts.voiceGestureKey != .off
        let modLabel = shortcuts.voiceGestureKey.label
        if !stt.isEnabled {
            if let activeToggle, hasGesture { return "Turn on to dictate with \(modLabel) or \(activeToggle)." }
            if hasGesture { return "Turn on to dictate with \(modLabel)." }
            if let activeToggle { return "Turn on to dictate with \(activeToggle)." }
            return "Turn on Voice to dictate in any app."
        }
        if stt.isRecording {
            if let activeToggle, hasGesture { return "Release \(modLabel), tap it again, or press \(activeToggle) to finish dictation." }
            if hasGesture { return "Release \(modLabel) or tap it again to finish dictation." }
            if let activeToggle { return "Press \(activeToggle) again to finish dictation." }
            return "Click Stop to finish dictation."
        }
        if hasGesture {
            let toggleSuffix = activeToggle.map { " · or press \($0)" } ?? ""
            return "Hold \(modLabel) to talk · double-tap for hands-free\(toggleSuffix)."
        }
        if let activeToggle {
            return "Press \(activeToggle) to start, and again to finish."
        }
        return "Choose a modifier key or record a shortcut below to dictate from any app."
    }

    public var body: some View {
        DetailPageScaffold(
            title: "Voice",
            subtitle: "Dictate into any app. Speech is recognized 100% on-device.",
            tint: UI.voiceAccent,
            trailing: { ModuleSwitch("Voice", isOn: $stt.isEnabled) }
        ) {
            recordingConsole
            dictationRoute
            replacementsCard
            learnedCard
            shortcutsCard
            microphoneCard
            textHandlingCard
            activityLogCard
        }
        .onAppear {
            stt.refreshPermissionStatus()
        }
    }

    private var recordingConsole: some View {
        let transcript = stt.isRecording || stt.isProcessing ? stt.partialTranscript : stt.lastTranscript
        let title = !stt.isEnabled ? "Dictation is off" : stt.isRecording ? "Listening…" :
            stt.isProcessing ? (stt.aiPostProcessEnabled ? "Polishing dictation…" : "Transcribing…") : "Start dictation"
        let instruction = stt.isProcessing && !stt.isRecording
            ? "Preparing the transcript. You can start another dictation." : statusDetail
        return OverviewColumns(primaryFraction: 0.47) {
            Button { stt.toggleRecording() } label: {
                HStack(spacing: 16) {
                    Image(systemName: stt.isRecording ? "stop.fill" : "mic.fill")
                        .font(.system(size: 25, weight: .medium))
                        .foregroundStyle(UI.voiceAccent)
                        .frame(width: 60, height: 60)
                        .background(Circle().fill(UI.voiceAccent.opacity(0.14)))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(UI.leadFont).foregroundStyle(UI.textPrimary)
                        Text(instruction)
                            .font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(ScalePressButtonStyle())
            .disabled(!stt.isEnabled)
            .accessibilityLabel(stt.isRecording ? "Stop dictation" : "Start dictation")
            .accessibilityHint(instruction)
            .actionTooltip(!stt.isEnabled ? "Turn on Voice to dictate" : stt.isRecording ? "Finish dictation" : "Start on-device dictation")
            if stt.isRecording {
                SegmentedMeterBar(progress: Double(stt.audioLevel), activeColor: UI.voiceAccent)
                    .frame(height: 24)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Microphone input level")
                    .accessibilityValue(Double(min(1, max(0, stt.audioLevel))).formatted(.percent.precision(.fractionLength(0))))
            }
            if !stt.selectedEnginePermissionsGranted {
                // Name only what is still missing.
                let needsSpeech = stt.speechModel == .apple && !stt.speechRecognitionAuthorized
                let missing = [stt.microphoneAuthorized ? nil : "microphone", needsSpeech ? "speech recognition" : nil].compactMap { $0 }
                Button("Grant \(missing.joined(separator: " and ")) access") {
                    Task { _ = await stt.requestSelectedEnginePermissions() }
                }
                .buttonStyle(PanelButtonStyle())
                .actionTooltip("Grant \(missing.map(\.localizedCapitalized).joined(separator: " and ")) access")
            }
            if let error = stt.errorMessage {
                Text(error).font(UI.secondaryFont).foregroundStyle(UI.stateError)
            }
        } secondary: {
            HStack {
                Text(stt.isRecording || stt.isProcessing ? "Live transcript" : "Last dictation")
                    .font(UI.cardTitleFont)
                Spacer()
                if !transcript.isEmpty, !stt.isRecording, !stt.isProcessing {
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(transcript, forType: .string)
                    }
                    .buttonStyle(PanelButtonStyle()).actionTooltip("Copy last transcript to clipboard")
                }
            }
            if transcript.isEmpty {
                Text(stt.isRecording ? "Listening for speech…" : stt.isProcessing ? "Finishing transcription…" : "Your next dictation will appear here.")
                    .font(UI.bodyFont).foregroundStyle(UI.textMuted)
            } else {
                let text = Text(transcript)
                    .font(.system(size: 22, weight: .medium)).foregroundStyle(UI.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ViewThatFits(in: .vertical) {
                    text.fixedSize(horizontal: false, vertical: true)
                    ScrollView { text }.frame(height: 120)
                }
                .frame(maxHeight: 120)
            }
        }
        .moduleLead()
    }

    private var dictationRoute: some View {
        ModuleSection("Dictation route", symbol: "waveform.path") {
            AdaptiveCardGrid(minimumColumnWidth: 174, maximumColumns: 3, spacing: UI.spaceMD) {
                routeStage("Microphone", symbol: "mic") {
                    LokiDropdownPill(microphones.first { $0.uniqueID == stt.microphoneID }?.localizedName ?? "System default") {
                        Button("System default") { stt.microphoneID = "" }
                        Divider()
                        ForEach(microphones, id: \.uniqueID) { mic in
                            Button(mic.localizedName) { stt.microphoneID = mic.uniqueID }
                        }
                    }
                    .actionTooltip("Choose the dictation microphone. System default follows the input set in macOS Sound settings")
                    .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification)) { _ in
                        microphones = MicrophoneCapture.connected()
                    }
                    .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification)) { _ in
                        microphones = MicrophoneCapture.connected()
                    }
                }
                routeStage("Clean up text", symbol: "sparkles") {
                    Toggle("Fix grammar and fillers", isOn: $stt.aiPostProcessEnabled)
                        .toggleStyle(.checkbox)
                        .actionTooltip("Remove filler words and fix grammar with \(engine.shortModelName)")
                    if stt.aiPostProcessEnabled {
                        LokiDropdownPill(stt.postProcessTone.displayTitle) {
                            ForEach(TonePreset.allCases) { tone in
                                Button(tone.displayTitle) { stt.postProcessTone = tone }
                            }
                        }
                        .actionTooltip("Choose the cleanup tone")
                    }
                }
                routeStage("Send transcript to", symbol: "arrow.turn.down.right") {
                    Toggle("Active text field", isOn: $stt.autoInsertAtCaret)
                        .toggleStyle(.checkbox)
                        .actionTooltip("Insert dictated text at your cursor")
                    Toggle("Clipboard", isOn: $stt.copyDictatedToClipboard)
                        .toggleStyle(.checkbox)
                        .actionTooltip("Keep a copy of the transcript on the clipboard")
                    if !stt.autoInsertAtCaret && !stt.copyDictatedToClipboard {
                        Text("Transcripts stay here under Last dictation.")
                            .font(UI.captionFont)
                            .foregroundStyle(UI.textSecondary)
                    }
                }
            }
        }
    }

    private func routeStage<Controls: View>(_ title: String, symbol: String,
                                            @ViewBuilder controls: () -> Controls) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: UI.spaceSM) {
                Image(systemName: symbol).foregroundStyle(UI.voiceAccent)
                Text(title).foregroundStyle(UI.textPrimary)
            }
            .font(UI.cardTitleFont)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            controls()
        }
        .font(UI.secondaryFont)
        .padding(UI.spaceMD)
        .frame(maxWidth: .infinity, minHeight: 100, maxHeight: .infinity, alignment: .topLeading)
        .tileSurface()
    }

    private var shortcutsCard: some View {
        ModuleDisclosure("Shortcuts and language", symbol: "keyboard", summary: languages.voiceCode.flatMap(OutputLanguage.name) ?? "Auto language") {
            VStack(alignment: .leading, spacing: UI.rowSpacing) {
                IconRow(icon: "globe", label: "Language", info: "Auto keeps the language you speak; choosing a language forces output in that language.") {
                    LanguagePicker(selection: $languages.voice)
                }
                PanelDivider(inset: UI.rowLabelInset)
                IconRow(
                    icon: "keyboard",
                    label: "Talk key (hold, or double-tap for hands-free)",
                    info: "Hold this key to talk and release to finish. Double-tap it to dictate hands-free."
                ) {
                    LokiDropdownPill(shortcuts.rightOptionEnabled ? shortcuts.voiceGestureKey.label : "Off") {
                        ForEach(ModifierTriggerKey.allCases) { key in
                            Button {
                                if key == .off {
                                    shortcuts.voiceGestureKey = .off
                                } else {
                                    shortcuts.rightOptionEnabled = true
                                    shortcuts.voiceGestureKey = key
                                }
                            } label: {
                                if shortcuts.voiceGestureKey == key {
                                    Label(key.label, systemImage: "checkmark")
                                } else {
                                    Text(key.label)
                                }
                            }
                        }
                    }
                    .actionTooltip("Choose the key you hold to talk")
                }
                PanelDivider(inset: UI.rowLabelInset)
                IconRow(
                    icon: "command",
                    label: "Dictation on or off shortcut",
                    info: "Click to record any custom key combination (or press Esc to cancel)."
                ) {
                    ShortcutRecorder(action: .dictation)
                }
            }
        }
    }

    private var microphoneCard: some View {
        ModuleDisclosure("Audio playback", symbol: "speaker.wave.2", summary: stt.dictationSound.label) {
            VStack(alignment: .leading, spacing: UI.rowSpacing) {
                IconRow(
                    icon: "speaker.slash.fill",
                    label: "Mute playing audio while dictating",
                    info: "Mutes speaker playback while the recording pill is visible so music or video is never transcribed, then restores volume."
                ) {
                    ModuleSwitch("Mute playing audio while dictating", isOn: $stt.muteOutputWhileDictating)
                }
                PanelDivider(inset: UI.rowLabelInset)
                IconRow(icon: "bell.fill", label: "Start and end sound") {
                    LokiDropdownPill(stt.dictationSound.label) {
                        ForEach(DictationSound.allCases) { sound in
                            Button {
                                stt.dictationSound = sound
                                sound.play(start: true)
                            } label: {
                                if stt.dictationSound == sound {
                                    Label(sound.label, systemImage: "checkmark")
                                } else {
                                    Text(sound.label)
                                }
                            }
                        }
                    }
                    .actionTooltip("Choose the sound played when dictation starts and ends")
                }
            }
        }
    }

    private var textHandlingCard: some View {
        ModuleDisclosure("Insertion and vocabulary", symbol: "text.cursor", summary: stt.smartSpacingEnabled ? "Smart spacing on" : "Smart spacing off") {
            VStack(alignment: .leading, spacing: UI.rowSpacing) {
                IconRow(
                    icon: "space",
                    label: "Smart spacing",
                    info: "Automatically adds a space before or after dictated text when inserting next to existing words or punctuation."
                ) {
                    ModuleSwitch("Smart spacing", isOn: $stt.smartSpacingEnabled)
                }
                PanelDivider(inset: UI.rowLabelInset)
                IconRow(
                    icon: "return",
                    label: "Quick send (press Return after inserting)",
                    info: "Automatically presses Return after inserting dictated text · great for sending messages in Slack or prompts in Claude Code."
                ) {
                    ModuleSwitch("Quick send", isOn: $stt.quickSendReturn)
                }
                PanelDivider(inset: UI.rowLabelInset)
                IconRow(
                    icon: "macwindow",
                    label: "Use on-screen text for names and terms",
                    info: "Reads visible words in the active window on-device (skipping password fields) so names and technical jargon are spelled accurately."
                ) {
                    ModuleSwitch("Use on-screen text for names and terms", isOn: $stt.useScreenContext)
                }
            }
        }
    }

    private var learnedCard: some View {
        ModuleSection("Learned words", symbol: "text.book.closed") {
            VStack(alignment: .leading, spacing: UI.rowSpacing) {
                IconRow(icon: "brain", label: "Learn my words, misheard words and spelling") {
                    ModuleSwitch("Learn my words", isOn: $learned.isEnabled,
                                 tooltip: "Loki remembers your names and terms, what dictation mishears, and whether you spell the British or American way")
                }
                Text(learned.isEmpty
                     ? "Nothing learned yet. A name or term is remembered after three rewrites or dictations, a misheard word after two clean-ups, and your spelling after a few rewrites. Only words and one spelling note are saved, never your text."
                     : "Used in Writing and Voice. Only words and one spelling note are saved, never your text.")
                    .font(UI.captionFont)
                    .foregroundStyle(UI.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)

                if !learned.style.isEmpty {
                    PanelDivider()
                    HStack(alignment: .top, spacing: UI.rowSpacing) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("How you spell")
                                .font(UI.bodyMediumFont)
                                .foregroundStyle(UI.textPrimary)
                            Text(learned.style)
                                .font(UI.bodyFont)
                                .foregroundStyle(UI.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                        Spacer(minLength: 0)
                        InlineConfirmDeleteButton(
                            id: "voice.learned.style",
                            symbol: "xmark",
                            tooltip: "Forget this spelling note",
                            confirmLabel: "Forget",
                            confirmTooltip: "Forget the spelling note"
                        ) {
                            withAnimation(reduceMotion ? nil : UI.Motion.quick) { learned.forgetStyle() }
                        }
                    }
                }

                if !learned.mishearings.isEmpty {
                    PanelDivider()
                    ForEach(learned.mishearings, id: \.self) { item in
                        HStack(spacing: UI.rowSpacing) {
                            Text("\"\(item.heard)\"")
                                .font(UI.bodyFont)
                                .foregroundStyle(UI.textSecondary)
                                .lineLimit(1)
                            Image(systemName: "arrow.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(UI.textTertiary)
                            Text(item.meant)
                                .font(UI.bodyMediumFont)
                                .foregroundStyle(UI.textPrimary)
                                .lineLimit(1)
                            Spacer()
                            InlineConfirmDeleteButton(
                                id: "voice.learned.heard.\(item.heard)",
                                symbol: "xmark",
                                tooltip: "Forget this misheard word",
                                confirmLabel: "Forget",
                                confirmTooltip: "Forget \"\(item.heard)\""
                            ) {
                                withAnimation(reduceMotion ? nil : UI.Motion.quick) { learned.remove(item) }
                            }
                        }
                    }
                }

                if !learned.words.isEmpty {
                    PanelDivider()
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: UI.spaceMD, alignment: .leading)],
                              alignment: .leading, spacing: UI.rowSpacing) {
                        ForEach(learned.words, id: \.self) { word in
                            HStack(spacing: UI.spaceXS) {
                                Text(word)
                                    .font(UI.bodyMediumFont)
                                    .foregroundStyle(UI.textPrimary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                InlineConfirmDeleteButton(
                                    id: "voice.learned.\(word)",
                                    symbol: "xmark",
                                    tooltip: "Forget this word",
                                    confirmLabel: "Forget",
                                    confirmTooltip: "Forget \"\(word)\""
                                ) {
                                    withAnimation(reduceMotion ? nil : UI.Motion.quick) { learned.remove(word) }
                                }
                            }
                        }
                    }
                }
                if !learned.isEmpty {
                    Button("Forget all…") { isConfirmingForgetAll = true }
                        .buttonStyle(PanelButtonStyle(isPrimary: false))
                        .actionTooltip("Forget everything Loki learned")
                }
            }
        }
        .onAppear { logStats = ActivityLog.stats() }
        .alert("Clear the activity log?", isPresented: $isConfirmingClearLog) {
            Button("Clear log", role: .destructive) {
                ActivityLog.clear()
                logStats = ActivityLog.stats()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes all \(logStats.entries) saved dictations and rewrites. It cannot be undone.")
        }
        .alert("Forget everything Loki learned?", isPresented: $isConfirmingForgetAll) {
            Button("Forget all", role: .destructive) { learned.clear() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes your learned words, misheard words and spelling note. Loki starts learning again from your next rewrites and dictations.")
        }
    }

    private var activityLogCard: some View {
        ModuleDisclosure("Activity log", symbol: "doc.text", summary: logEnabled ? "\(logStats.entries) entries" : "Off") {
            VStack(alignment: .leading, spacing: UI.rowSpacing) {
                IconRow(icon: "doc.text", label: "Keep a private log of dictations and rewrites") {
                    ModuleSwitch("Keep a private log", isOn: $logEnabled,
                                 tooltip: "Save each dictation and rewrite, with its text, in a private file on this Mac")
                }
                Text("Saves what was heard and what was inserted, each rewrite you applied, and rewrites that failed, including the text. It stays on this Mac in a file only you can read.")
                    .font(UI.captionFont)
                    .foregroundStyle(UI.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                if logStats.entries > 0 {
                    HStack(spacing: UI.spaceSM) {
                        Text("\(logStats.entries) entries · \(ByteCountFormatter.string(fromByteCount: Int64(logStats.bytes), countStyle: .file))")
                            .font(UI.secondaryFont.monospacedDigit())
                            .foregroundStyle(UI.textSecondary)
                        Spacer()
                        Button("Show in Finder") {
                            if let url = ActivityLog.url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        }
                        .buttonStyle(PanelButtonStyle(isPrimary: false))
                        .actionTooltip("Show the log file in Finder")
                        Button("Clear log…") { isConfirmingClearLog = true }
                            .buttonStyle(PanelButtonStyle(isPrimary: false))
                            .actionTooltip("Delete every saved log entry")
                    }
                }
            }
        }
    }

    private var replacementsCard: some View {
        ModuleSection("Word replacements", symbol: "text.badge.checkmark") {
            VStack(alignment: .leading, spacing: UI.rowSpacing) {
                HStack(spacing: UI.spaceSM) {
                    TextField("Heard phrase (e.g. cloud coat)…", text: $stt.draftHeard)
                        .textFieldStyle(.plain)
                        .font(UI.bodyFont)
                        .foregroundStyle(UI.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .insetWell()

                    Image(systemName: "arrow.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(UI.textTertiary)

                    TextField("Replace with (e.g. Claude Code)…", text: $stt.draftReplacement)
                        .textFieldStyle(.plain)
                        .font(UI.bodyFont)
                        .foregroundStyle(UI.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .insetWell()
                        .onSubmit {
                            stt.addWordReplacement(heard: stt.draftHeard, replacement: stt.draftReplacement)
                        }

                    let canAddWord = !stt.draftHeard.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        && !stt.draftReplacement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    Button("Add") {
                        withAnimation(reduceMotion ? nil : UI.Motion.quick) {
                            stt.addWordReplacement(heard: stt.draftHeard, replacement: stt.draftReplacement)
                        }
                    }
                    .buttonStyle(PanelButtonStyle(isPrimary: true))
                    .disabled(!canAddWord)
                    .actionTooltip("Add word replacement rule", enabled: canAddWord)
                }

                if !stt.wordReplacements.isEmpty {
                    PanelDivider()
                    let rules = stt.wordReplacements
                    ForEach(showsAllReplacements ? rules : Array(rules.prefix(5))) { item in
                        let shortHeard = item.heard.count > 30 ? String(item.heard.prefix(30)) + "…" : item.heard
                        HStack(spacing: UI.rowSpacing) {
                            Text("\"\(item.heard)\"")
                                .font(UI.bodyFont)
                                .foregroundStyle(UI.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Image(systemName: "arrow.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(UI.textTertiary)
                            Text(item.replacement)
                                .font(UI.bodyMediumFont)
                                .foregroundStyle(UI.textPrimary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer()
                            InlineConfirmDeleteButton(
                                id: "voice.word.\(item.id)",
                                symbol: "xmark",
                                tooltip: "Remove replacement",
                                confirmLabel: "Remove",
                                confirmTooltip: "Remove \"\(shortHeard)\""
                            ) {
                                stt.removeWordReplacement(item.id)
                            }
                        }
                    }
                    if rules.count > 5 {
                        Button(showsAllReplacements ? "Show fewer" : "Show all \(rules.count.formatted())") {
                            withAnimation(reduceMotion ? nil : UI.Motion.quick) { showsAllReplacements.toggle() }
                        }
                        .buttonStyle(PanelButtonStyle())
                        .actionTooltip(showsAllReplacements ? "Show only the first five rules" : "Show every word replacement rule")
                    }
                }
            }
        }
    }
}
