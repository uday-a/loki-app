import AppKit
@preconcurrency import AVFoundation
import Foundation
import os
@preconcurrency import Speech

@MainActor
struct VoiceReleaseTargetLatch {
    private(set) var snapshot: VoiceReleaseSnapshot?
    private(set) var didCapture = false

    mutating func captureIfNeeded(_ capture: () -> VoiceReleaseSnapshot) {
        guard !didCapture else { return }
        snapshot = capture()
        didCapture = true
    }

    mutating func reset() {
        snapshot = nil
        didCapture = false
    }
}

/// Visual style of the floating dictation indicator.
public enum RecordingDisplayStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case capsule = "capsule"
    case notch = "notch"
    case minimal = "minimal"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .capsule: return "Capsule"
        case .notch: return "Notch"
        case .minimal: return "Minimal"
        }
    }
}

/// User-defined phrase replacement applied deterministically to dictated transcripts
/// (e.g. "low-key" -> "Loki", "cloud coat" -> "Claude Code").
public struct WordReplacement: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var heard: String
    public var replacement: String

    public init(id: UUID = UUID(), heard: String, replacement: String) {
        self.id = id
        self.heard = heard
        self.replacement = replacement
    }

    public static let defaults: [WordReplacement] = [
        WordReplacement(heard: "low-key", replacement: "Loki"),
        WordReplacement(heard: "low key", replacement: "Loki"),
        WordReplacement(heard: "cloud coat", replacement: "Claude Code"),
        WordReplacement(heard: "cloud code", replacement: "Claude Code"),
        WordReplacement(heard: "bisfer flow", replacement: "Wispr Flow"),
    ]
}

@MainActor
final class VoiceStartupState {
    private(set) var sessionID = 0
    private(set) var isStarting = false
    var stopAfterStart = false

    func begin() -> Int {
        sessionID += 1
        isStarting = true
        stopAfterStart = false
        return sessionID
    }

    func isCurrent(_ session: Int, enabled: Bool) -> Bool {
        enabled && session == sessionID
    }

    func invalidate() {
        sessionID += 1
        isStarting = false
        stopAfterStart = false
    }

    /// Returns the release intent only for the still-current start.
    func finish(_ session: Int) -> Bool? {
        guard session == sessionID, isStarting else { return nil }
        isStarting = false
        let shouldStop = stopAfterStart
        stopAfterStart = false
        return shouldStop
    }
}

/// Offline Speech-to-Text & AI Post-Processing module.
/// Records microphone audio locally, optionally polishes grammar/filler words,
/// and inserts at the caret.
@Observable
@MainActor
public final class SpeechToTextService {
    public static let shared = SpeechToTextService()

    private static let enabledKey = "stt.isEnabled"
    private static let aiPostProcessKey = "stt.aiPostProcessEnabled"
    private static let postProcessToneKey = "stt.postProcessTone"
    private static let autoInsertKey = "stt.autoInsertAtCaret"
    private static let microphoneKey = "stt.microphoneID"
    private static let speechModelKey = "stt.speechModel"
    private static let legacyParakeetKey = "stt.useParakeet"
    private static let screenContextKey = "stt.useScreenContext"
    private static let muteOutputKey = "stt.muteOutputWhileDictating"
    private static let startToneKey = "stt.playStartTone"      // legacy on/off, read once for migration
    private static let soundKey = "stt.dictationSound"
    private static let displayStyleKey = "stt.recordingDisplayStyle"
    private static let smartSpacingKey = "stt.smartSpacingEnabled"
    private static let copyToClipboardKey = "stt.copyDictatedToClipboard"
    private static let quickSendKey = "stt.quickSendReturn"
    private static let replacementsKey = "stt.wordReplacements"

    private let defaults: UserDefaults

    public var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Self.enabledKey)
            if Self.shouldCancelForDisable(enabled: isEnabled, isRecording: isRecording,
                                           isStarting: isStarting, isProcessing: isProcessing,
                                           isDelivering: isDeliveringTranscript) {
                cancelRecording()
            }
            if isEnabled && !oldValue { prewarmSpeechModel() }
            if isEnabled != oldValue {
                HotkeyManager.shared.reload()             // ⌥D and the Right ⌥ monitors follow the module
                MLXServerController.shared.syncWithDemand()
            }
        }
    }

    public private(set) var isRecording: Bool = false {
        didSet { updateVisibleRecording() }
    }
    public private(set) var isProcessing: Bool = false
    public private(set) var partialTranscript: String = ""
    public private(set) var lastTranscript: String = ""
    public private(set) var audioLevel: Float = 0.0
    public private(set) var microphoneAuthorized: Bool = false
    public private(set) var speechRecognitionAuthorized: Bool = false
    public private(set) var permissionsGranted: Bool = false
    public var selectedEnginePermissionsGranted: Bool {
        Self.hasRequiredPermissions(for: speechModel, microphoneAuthorized: microphoneAuthorized,
                                   speechRecognitionAuthorized: speechRecognitionAuthorized)
    }
    public var errorMessage: String? = nil

    public var aiPostProcessEnabled: Bool {
        didSet {
            defaults.set(aiPostProcessEnabled, forKey: Self.aiPostProcessKey)
            if aiPostProcessEnabled != oldValue { MLXServerController.shared.syncWithDemand() }
        }
    }

    public var postProcessTone: TonePreset {
        didSet { defaults.set(postProcessTone.rawValue, forKey: Self.postProcessToneKey) }
    }

    /// Unique ID of the microphone to dictate with; empty means whatever
    /// macOS uses as its input. A chosen mic that is not connected falls back
    /// to the system input.
    public var microphoneID: String {
        didSet { defaults.set(microphoneID, forKey: Self.microphoneKey) }
    }

    /// The model that turns dictation into text. Set on the Models page.
    public var speechModel: SpeechModel {
        didSet { defaults.set(speechModel.rawValue, forKey: Self.speechModelKey) }
    }

    /// Read the text of the window being dictated into (Accessibility, on
    /// device) to bias recognition toward its names and terms and to give the
    /// AI clean-up context. Skipped for password fields and apps Loki is off in.
    /// Mute speakers that are playing while the dictation pill is up, so
    /// music or video isn't transcribed; restored on release.
    public var muteOutputWhileDictating: Bool {
        didSet {
            defaults.set(muteOutputWhileDictating, forKey: Self.muteOutputKey)
            if muteOutputWhileDictating && isDictatingVisibly { OutputMuter.shared.mute() }
            if !muteOutputWhileDictating { OutputMuter.shared.restore() }
        }
    }

    /// The cue when the pill appears (you can start speaking) and when the
    /// recording ends.
    public var dictationSound: DictationSound {
        didSet { defaults.set(dictationSound.rawValue, forKey: Self.soundKey) }
    }

    /// True exactly while a visible dictation records: not during the
    /// invisible speculative capture (a tap would blip the music or chime)
    /// and never past release, cancel or recovery, which all clear the flags.
    private var isDictatingVisibly = false

    private func updateVisibleRecording() {
        let visible = isRecording && !indicatorPending
        guard visible != isDictatingVisibly else { return }
        isDictatingVisibly = visible
        DictationEscapeTap.shared.setActive(visible)        // Escape cancels, never reaches the app below
        guard visible else {
            OutputMuter.shared.restore()              // unmute first so the end cue is heard
            dictationSound.play(start: false)
            return
        }
        dictationSound.play(start: true)
        // Mute just after the cue so it is still heard.
        let delay = dictationSound.startDuration
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.isDictatingVisibly, self.muteOutputWhileDictating else { return }
            OutputMuter.shared.mute()
        }
    }

    public var useScreenContext: Bool {
        didSet { defaults.set(useScreenContext, forKey: Self.screenContextKey) }
    }
    private var screenContextTask: Task<ScreenContext?, Never>?

    public var autoInsertAtCaret: Bool {
        didSet { defaults.set(autoInsertAtCaret, forKey: Self.autoInsertKey) }
    }

    public var recordingDisplayStyle: RecordingDisplayStyle {
        didSet { defaults.set(recordingDisplayStyle.rawValue, forKey: Self.displayStyleKey) }
    }

    /// Automatically inserts a leading/trailing space when dictating adjacent to words.
    public var smartSpacingEnabled: Bool {
        didSet { defaults.set(smartSpacingEnabled, forKey: Self.smartSpacingKey) }
    }

    /// Keeps the dictated transcript on the clipboard even after inserting at the caret.
    public var copyDictatedToClipboard: Bool {
        didSet { defaults.set(copyDictatedToClipboard, forKey: Self.copyToClipboardKey) }
    }

    /// Presses Return automatically after inserting dictated text (chat/prompt submit).
    public var quickSendReturn: Bool {
        didSet { defaults.set(quickSendReturn, forKey: Self.quickSendKey) }
    }

    /// Deterministic phrase replacements ("cloud coat" -> "Claude Code").
    public var wordReplacements: [WordReplacement] {
        didSet {
            if let data = try? JSONEncoder().encode(wordReplacements) {
                defaults.set(data, forKey: Self.replacementsKey)
            }
        }
    }

    /// Draft fields for adding a new word replacement on the Voice page.
    public var draftHeard: String = ""
    public var draftReplacement: String = ""

    public func addWordReplacement(heard: String, replacement: String) {
        let h = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        let r = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !h.isEmpty, !r.isEmpty else { return }
        if let idx = wordReplacements.firstIndex(where: { $0.heard.caseInsensitiveCompare(h) == .orderedSame }) {
            wordReplacements[idx].replacement = r
        } else {
            wordReplacements.append(WordReplacement(heard: h, replacement: r))
        }
        draftHeard = ""
        draftReplacement = ""
    }

    public func removeWordReplacement(_ id: UUID) {
        wordReplacements.removeAll { $0.id == id }
    }

    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var configChangeObserver: NSObjectProtocol?
    /// SpeechAnalyzerEngine on macOS 26+ (typed `Any` to keep the property
    /// available on older macOS); nil when using the SFSpeechRecognizer path.
    private var analyzerEngine: Any?
    private let startupState = VoiceStartupState()
    private var isStarting: Bool { startupState.isStarting }
    private var stopAfterStart: Bool {
        get { startupState.stopAfterStart }
        set { startupState.stopAfterStart = newValue }
    }
    /// Capture started speculatively at Right ⌥ key-down (so the first word is
    /// never lost); the indicator appears only once it is confirmed as a hold,
    /// and a tap discards the audio silently.
    private var indicatorPending = false {
        didSet { updateVisibleRecording() }
    }

    // MARK: Recovery state
    /// Short message shown in the dictation pill (errors, "copied" notices),
    /// so failures are visible without opening the Voice page.
    public private(set) var notice: String?
    /// How the last dictation was delivered, shown briefly after its result is known.
    public enum Outcome: Equatable, Sendable { case inserted, pasteRequested, saved, copied, ready }
    public private(set) var outcome: Outcome?
    public private(set) var isDeliveringTranscript = false
    private var noticeHideWork: DispatchWorkItem?
    /// Started by holding Right ⌥ (vs ⌥D toggle): the watchdog may end it if
    /// the key's release was missed (e.g. a password field blocks key events).
    private var heldByGesture = false
    private var watchdog: Timer?
    private var stateSince = Date()
    private var missedReleaseTicks = 0
    /// First-use model download legitimately takes longer than a stuck start.
    private var isDownloadingModel = false
    private static let maxRecordingDuration: TimeInterval = 600
    private static let maxStuckDuration: TimeInterval = 8
    /// Per-stage timings so slow or broken dictations can be diagnosed:
    /// `log stream --predicate 'subsystem == "com.uday.loki" && category == "voice"'`
    private let log = Logger(subsystem: "com.uday.loki", category: "voice")
    private var pressedAt = Date()
    private var releasedAt = Date()
    private var speechRecognizer: SFSpeechRecognizer?
    private var targetCaretOnStart: CaretInfo?
    private var releaseTargetLatch = VoiceReleaseTargetLatch()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.isEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        // Off by default: pasting what the speech model heard is instant and
        // never rewords; clean-up added 0.25–0.7 s per dictation.
        self.aiPostProcessEnabled = defaults.object(forKey: Self.aiPostProcessKey) as? Bool ?? false
        self.microphoneID = defaults.string(forKey: Self.microphoneKey) ?? ""
        self.speechModel = defaults.string(forKey: Self.speechModelKey).flatMap(SpeechModel.init(rawValue:))
            ?? (defaults.bool(forKey: Self.legacyParakeetKey) ? .parakeetUltra : .apple)
        self.useScreenContext = defaults.object(forKey: Self.screenContextKey) as? Bool ?? true
        self.muteOutputWhileDictating = defaults.object(forKey: Self.muteOutputKey) as? Bool ?? true
        if let raw = defaults.string(forKey: Self.soundKey), let sound = DictationSound(rawValue: raw) {
            self.dictationSound = sound
        } else {
            self.dictationSound = defaults.object(forKey: Self.startToneKey) as? Bool == false ? .off : .chime
        }
        OutputMuter.shared.restoreAfterCrash()
        if let rawTone = defaults.string(forKey: Self.postProcessToneKey),
           let tone = TonePreset(rawValue: rawTone) {
            self.postProcessTone = tone
        } else {
            self.postProcessTone = .fixAndPolish
        }
        self.autoInsertAtCaret = defaults.object(forKey: Self.autoInsertKey) as? Bool ?? true
        self.recordingDisplayStyle = defaults.string(forKey: Self.displayStyleKey)
            .flatMap(RecordingDisplayStyle.init(rawValue:)) ?? .capsule
        self.smartSpacingEnabled = defaults.object(forKey: Self.smartSpacingKey) as? Bool ?? true
        self.copyDictatedToClipboard = defaults.object(forKey: Self.copyToClipboardKey) as? Bool ?? false
        self.quickSendReturn = defaults.object(forKey: Self.quickSendKey) as? Bool ?? false
        if let data = defaults.data(forKey: Self.replacementsKey),
           let decoded = try? JSONDecoder().decode([WordReplacement].self, from: data) {
            self.wordReplacements = decoded
        } else {
            self.wordReplacements = WordReplacement.defaults
        }
        self.speechRecognizer = Self.recognizer(for: nil)
        refreshPermissionStatus()
        if isEnabled { prewarmSpeechModel() }
        DictationEscapeTap.shared.onEscape = { [weak self] in
            self?.log.info("Escape: dictation cancelled")
            self?.cancelRecording()
        }
    }

    /// Loads the speech model and finishes the per-language checks before the
    /// first press, so even the first dictation starts instantly. Skipped
    /// while Voice is off, so a disabled module holds no model in memory.
    private func prewarmSpeechModel() {
        if #available(macOS 26.0, *) {
            Task { await SpeechAnalyzerEngine.prewarm(code: LanguagePreferences.shared.voiceCode) }
        }
    }

    // MARK: - Permissions

    public func refreshPermissionStatus() {
        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        let speechStatus = SFSpeechRecognizer.authorizationStatus()
        microphoneAuthorized = (micStatus == .authorized)
        speechRecognitionAuthorized = (speechStatus == .authorized)
        permissionsGranted = (microphoneAuthorized && speechRecognitionAuthorized)
    }

    /// macOS shows its permission prompt only once. After "Don't Allow" a request
    /// answers "denied" without asking, so open the Settings pane instead.
    private func openPrivacySettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    public func requestMicrophonePermission() async -> Bool {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .denied {
            openPrivacySettings("Privacy_Microphone")
            return false
        }
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        refreshPermissionStatus()
        return granted
    }

    public func requestSpeechRecognitionPermission() async -> Bool {
        if SFSpeechRecognizer.authorizationStatus() == .denied {
            openPrivacySettings("Privacy_SpeechRecognition")
            return false
        }
        let granted = await Self.speechAuthorization()
        refreshPermissionStatus()
        return granted
    }

    private static func speechAuthorization() async -> Bool {
        await withCheckedContinuation { continuation in
            // @Sendable: macOS calls this on its own queue. Without it the closure is
            // main-actor isolated and Swift traps (LOKI-6, build 118).
            SFSpeechRecognizer.requestAuthorization { @Sendable status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    public func requestPermissions() async -> Bool {
        let micGranted = await AVCaptureDevice.requestAccess(for: .audio)
        let speechGranted = await Self.speechAuthorization()
        microphoneAuthorized = micGranted
        speechRecognitionAuthorized = speechGranted
        permissionsGranted = micGranted && speechGranted
        return permissionsGranted
    }

    /// Requests only the permissions needed by the selected speech engine.
    /// Local speech models use the microphone directly and do not use Apple Speech.
    @discardableResult
    public func requestSelectedEnginePermissions() async -> Bool {
        if !microphoneAuthorized, !(await requestMicrophonePermission()) { return false }
        if speechModel == .apple && !speechRecognitionAuthorized,
           !(await requestSpeechRecognitionPermission()) { return false }
        return Self.hasRequiredPermissions(for: speechModel, microphoneAuthorized: microphoneAuthorized,
                                           speechRecognitionAuthorized: speechRecognitionAuthorized)
    }

    nonisolated static func hasRequiredPermissions(for model: SpeechModel, microphoneAuthorized: Bool,
                                                   speechRecognitionAuthorized: Bool) -> Bool {
        microphoneAuthorized && (model != .apple || speechRecognitionAuthorized)
    }

    // MARK: - Recording Lifecycle

    public func toggleRecording() {
        guard isEnabled else { return }
        if isRecording {
            stopRecordingAndFinalize()
        } else {
            Task { @MainActor in
                await startRecording()
            }
        }
    }

    /// `showIndicator: false` = speculative start at key-down: audio is
    /// captured but nothing is shown until `confirmSpeculativeRecording()`.
    public func startRecording(showIndicator: Bool = true) async {
        // A previous dictation still being cleaned up must not block a new one.
        guard isEnabled, !isRecording, !isStarting else {
            log.info("start ignored: enabled=\(self.isEnabled) recording=\(self.isRecording) starting=\(self.isStarting)")
            return
        }
        pressedAt = Date()
        errorMessage = nil
        indicatorPending = !showIndicator
        outcome = nil
        isDeliveringTranscript = false
        releaseTargetLatch.reset()
        notice = nil
        if showIndicator == false { heldByGesture = true }
        let session = startupState.begin()
        // Read the screen in parallel with opening the mic; nothing waits on it.
        screenContextTask = useScreenContext ? Self.readScreenContext() : nil
        // Cleanup runs when you finish: load the model while you speak.
        if aiPostProcessEnabled { MLXServerController.shared.noteUse() }
        startWatchdog()
        defer {
            if startupState.finish(session) == true && isRecording {
                stopRecordingAndFinalize()        // released while still starting
            }
        }

        if !selectedEnginePermissionsGranted {
            let granted = await requestSelectedEnginePermissions()
            guard isCurrentStartup(session) else { return }
            guard granted else {
                let speechRequired = speechModel == .apple
                errorMessage = speechRequired
                    ? "Microphone and Speech Recognition access are required in System Settings → Privacy & Security."
                    : "Microphone access is required in System Settings → Privacy & Security."
                if !indicatorPending {
                    flash(speechRequired ? "Allow Microphone and Speech Recognition access in System Settings"
                                         : "Allow Microphone access in System Settings")
                }
                heldByGesture = false
                return
            }
        }

        // A downloaded model. If it can't start, Apple's recognizer takes over below.
        if speechModel != .apple, await startWithLocalModel(speechModel, session: session) { return }
        guard isCurrentStartup(session) else { return }

        if !speechRecognitionAuthorized {
            errorMessage = "Apple speech needs Speech Recognition access, and the selected local model could not start."
            if !indicatorPending { flash("Allow Speech Recognition access or check the local model in Models") }
            heldByGesture = false
            return
        }

        // macOS 26+: Apple's SpeechAnalyzer, when it supports the language.
        if #available(macOS 26.0, *) {
            let locale = await SpeechAnalyzerEngine.supportedLocale(for: LanguagePreferences.shared.voiceCode)
            guard isCurrentStartup(session) else { return }
            if let locale, await startWithSpeechAnalyzer(locale: locale, session: session) { return }
        }
        guard isCurrentStartup(session) else { return }

        // The fallback recognizer only starts on a confirmed hold.
        if indicatorPending { return }

        // Fallback: SFSpeechRecognizer, in the chosen Voice language (Auto = system).
        speechRecognizer = Self.recognizer(for: LanguagePreferences.shared.voiceCode)
        guard let recognizer = speechRecognizer else {
            errorMessage = "Speech recognizer is currently unavailable."
            flash("Speech recognition is unavailable right now")
            heldByGesture = false
            return
        }
        if let notice = Self.fallbackRecognizerNotice(isAvailable: recognizer.isAvailable,
                                                      supportsOnDevice: recognizer.supportsOnDeviceRecognition) {
            errorMessage = notice
            flash(notice)
            heldByGesture = false
            return
        }

        // Capture the focused app/caret before recording starts so we can insert
        // directly at the exact cursor position when the user finishes speaking.
        targetCaretOnStart = AccessibilityService.shared.getCaretContext()
        partialTranscript = ""
        audioLevel = 0.0

        let engine = AVAudioEngine()
        if !microphoneID.isEmpty { MicrophoneSelector.use(uid: microphoneID, on: engine) }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true
        request.contextualStrings = PersonalizationProfile.current?.recognitionVocabulary() ?? []

        guard installMicTap(on: engine, feeding: request) else {
            errorMessage = "No working microphone was found."
            flash("No working microphone found · check System Settings › Sound › Input")
            heldByGesture = false
            return
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            engine.inputNode.removeTap(onBus: 0)
            errorMessage = "Could not start microphone: \(error.localizedDescription)"
            flash("Couldn't start the microphone")
            heldByGesture = false
            return
        }

        self.audioEngine = engine
        self.recognitionRequest = request
        // A Bluetooth headset switches into its microphone profile right after
        // the mic opens; macOS reports that as a configuration change and the
        // engine stops itself, so no audio reached the recognizer and release
        // inserted nothing. Rebuild the tap on the new device and restart.
        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.restartAudioAfterDeviceChange() }
        }
        self.isRecording = true
        VoiceOverlayController.shared.show()

        self.recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let hasError = error != nil
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let text, !text.isEmpty {
                    self.partialTranscript = text
                }
                if (isFinal || hasError) && self.isRecording {
                    self.stopRecordingAndFinalize()
                }
            }
        }
    }

    @available(macOS 26.0, *)
    private func startWithSpeechAnalyzer(locale: Locale, session: Int) async -> Bool {
        partialTranscript = ""
        audioLevel = 0.0
        let engine = SpeechAnalyzerEngine()
        analyzerEngine = engine
        engine.microphoneID = microphoneID
        engine.screenContext = screenContextTask
        engine.onText = { [weak self] text in
            guard let self, self.isCurrentStartup(session), !text.isEmpty else { return }
            self.partialTranscript = text
        }
        engine.onLevel = { [weak self] level in
            guard let self, self.isCurrentStartup(session) else { return }
            self.audioLevel = level
        }
        do {
            try await engine.start(locale: locale, onMicReady: { [weak self] in
                // Recording as soon as audio flows; the model catches up from
                // the buffered audio, so there is nothing to wait for.
                guard let self, self.isCurrentStartup(session) else { return }
                self.analyzerEngine = engine
                self.isRecording = true
                if !self.indicatorPending { VoiceOverlayController.shared.show() }
                self.log.info("mic live after \(Int(Date().timeIntervalSince(self.pressedAt) * 1000)) ms")
            }, onModelDownload: { [weak self] in
                let name = OutputLanguage.name(locale.language.languageCode?.identifier ?? "") ?? locale.identifier
                guard let self, self.isCurrentStartup(session) else { return }
                self.isDownloadingModel = true
                self.errorMessage = "Downloading the \(name) speech model (first time only)…"
            })
        } catch {
            // Unsupported or failed: undo and let the caller fall back to SFSpeechRecognizer.
            log.error("SpeechAnalyzer start failed: \(error.localizedDescription, privacy: .public)")
            await engine.cancel()
            if isCurrentStartup(session) {
                analyzerEngine = nil
                isRecording = false
                VoiceOverlayController.shared.hide()
            }
            return false
        }
        guard isCurrentStartup(session) else {
            // Recovered or cancelled while starting: don't resurrect it.
            await engine.cancel()
            return true
        }
        isDownloadingModel = false
        log.info("analyzer ready after \(Int(Date().timeIntervalSince(self.pressedAt) * 1000)) ms")
        errorMessage = nil
        // Captured after the mic is live so it never delays the start.
        targetCaretOnStart = AccessibilityService.shared.getCaretContext()
        return true
    }

    private func startWithLocalModel(_ model: SpeechModel, session: Int) async -> Bool {
        partialTranscript = ""
        audioLevel = 0.0
        let engine = LocalSpeechEngine(model: model)
        analyzerEngine = engine
        engine.microphoneID = microphoneID
        engine.onLevel = { [weak self] level in
            guard let self, self.isCurrentStartup(session) else { return }
            self.audioLevel = level
        }
        do {
            try await engine.start(onMicReady: { [weak self] in
                guard let self, self.isCurrentStartup(session) else { return }
                self.analyzerEngine = engine
                self.isRecording = true
                if !self.indicatorPending { VoiceOverlayController.shared.show() }
            }, onModelDownload: { [weak self] in
                guard let self, self.isCurrentStartup(session) else { return }
                self.isDownloadingModel = true
                self.errorMessage = "Downloading the \(model.name) speech model (first time only)…"
            })
        } catch {
            log.error("\(model.rawValue, privacy: .public) start failed: \(error.localizedDescription, privacy: .public)")
            engine.cancel()
            if isCurrentStartup(session) {
                analyzerEngine = nil
                isRecording = false
                VoiceOverlayController.shared.hide()
            }
            return false
        }
        guard isCurrentStartup(session) else {
            engine.cancel()
            return true
        }
        isDownloadingModel = false
        errorMessage = nil
        targetCaretOnStart = AccessibilityService.shared.getCaretContext()
        return true
    }

    private func isCurrentStartup(_ session: Int) -> Bool {
        startupState.isCurrent(session, enabled: isEnabled)
    }

    nonisolated static func shouldPostQuickSendReturn(enabled: Bool, quickSendEnabled: Bool,
                                                       currentSession: Int, receiptSession: Int) -> Bool {
        enabled && quickSendEnabled && currentSession == receiptSession
    }

    nonisolated static func outcome(for paste: ClipboardPasteOutcome, exactReadback: Bool) -> Outcome {
        switch paste {
        case .posted: return exactReadback ? .inserted : .pasteRequested
        case .copiedToClipboard: return .copied
        case .refused: return .saved
        }
    }

    nonisolated static func shouldPublishDeliveryOutcome(enabled: Bool, currentSession: Int,
                                                          deliverySession: Int) -> Bool {
        enabled && currentSession == deliverySession
    }

    nonisolated static func shouldKeepVoiceTranscriptOnClipboard(hasVerifiedField: Bool, copyPreference: Bool,
                                                                  releaseChangeCount: Int?, currentChangeCount: Int) -> Bool {
        copyPreference || (!hasVerifiedField
            && (releaseChangeCount == nil || releaseChangeCount == currentChangeCount))
    }

    nonisolated static func shouldCancelForDisable(enabled: Bool, isRecording: Bool, isStarting: Bool,
                                                    isProcessing: Bool, isDelivering: Bool) -> Bool {
        !enabled && (isRecording || isStarting || isProcessing || isDelivering)
    }

    /// Why Apple's older recognizer can't take this dictation, or nil when it can.
    /// Without on-device support it would send the audio to Apple's servers,
    /// so Loki refuses instead of quietly leaving the Mac.
    nonisolated static func fallbackRecognizerNotice(isAvailable: Bool, supportsOnDevice: Bool) -> String? {
        guard isAvailable else { return "Speech recognition is unavailable right now" }
        guard supportsOnDevice else { return "On-device speech isn't available for this language · try Parakeet Ultra in Models" }
        return nil
    }

    /// Taps the engine's current input device and streams it to the recognizer.
    /// Returns false when the input has no usable format (no mic): installing
    /// a tap with a zero-rate format raises an exception and crashes the app.
    @discardableResult
    private func installMicTap(on engine: AVAudioEngine, feeding request: SFSpeechAudioBufferRecognitionRequest) -> Bool {
        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { return false }
        inputNode.removeTap(onBus: 0)
        // @Sendable: the audio thread calls this. Without it the closure is
        // main-actor isolated and Swift traps (same as LOKI-6).
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable [weak self] buffer, _ in
            request.append(buffer)
            let level = Self.normalizedAudioLevel(from: buffer)
            Task { @MainActor [weak self] in
                self?.audioLevel = level
            }
        }
        return true
    }

    private func restartAudioAfterDeviceChange() {
        guard isRecording, let engine = audioEngine, let request = recognitionRequest else { return }
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            // Device still switching; try again shortly.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                MainActor.assumeIsolated { self?.restartAudioAfterDeviceChange() }
            }
            return
        }
        installMicTap(on: engine, feeding: request)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            errorMessage = "Microphone changed and could not restart: \(error.localizedDescription)"
        }
    }

    /// True while capture runs silently from a key-down that hasn't been
    /// confirmed as dictation yet.
    public var isSpeculative: Bool { indicatorPending }

    /// Right ⌘ double-tap: keep listening with the key released until the next
    /// tap. The silent capture from the first tap carries on, so nothing said
    /// between the taps is lost; the missed-release watchdog no longer applies.
    public func confirmHandsFreeRecording() {
        heldByGesture = false
        log.info("hands-free dictation; tap Right ⌘ to finish")
        confirmSpeculativeRecording()
    }

    /// Right ⌘ held past the tap threshold: show the indicator for the capture
    /// that has been running since key-down (or start one if it never began).
    public func confirmSpeculativeRecording() {
        guard indicatorPending else {
            if !isRecording && !isStarting { Task { await startRecording() } }
            return
        }
        indicatorPending = false
        if isRecording {
            VoiceOverlayController.shared.show()
        } else if !isStarting {
            Task { await startRecording() }       // speculative start failed or fell back
        }
        log.info("hold confirmed; capture running since key-down")
    }

    /// It was a tap (or ⌥ used as a modifier): drop the speculative capture.
    public func cancelSpeculativeRecording() {
        guard indicatorPending else { return }
        indicatorPending = false
        if isStarting {
            cancelRecording()
        } else if isRecording {
            cancelRecording()
        }
    }

    public func stopRecordingAndFinalize() {
        guard isStarting || isRecording else { return }
        releaseTargetLatch.captureIfNeeded { AccessibilityService.shared.captureVoiceReleaseSnapshot() }
        VoicePillTarget.shared.capture(for: releaseTargetLatch.snapshot?.target)
        if isStarting {
            stopAfterStart = true
            return
        }
        guard isRecording else { return }
        heldByGesture = false
        releasedAt = Date()
        log.info("released after \(Int(self.releasedAt.timeIntervalSince(self.pressedAt) * 1000)) ms of recording")
        isRecording = false
        audioLevel = 0.0
        isProcessing = true
        let session = startupState.sessionID
        let snapshotAtRelease = releaseTargetLatch.snapshot
        let analyzer = analyzerEngine
        analyzerEngine = nil
        if analyzer == nil { tearDownAudioEngine() }

        Task { @MainActor [weak self] in
            let finalText: String?
            if let engine = analyzer as? LocalSpeechEngine {
                finalText = await engine.finish()
            } else if #available(macOS 26.0, *), let engine = analyzer as? SpeechAnalyzerEngine {
                // SpeechAnalyzer finalizes the last words before returning.
                finalText = await engine.finish()
            } else {
                // SFSpeechRecognizer delivers the last words just after audio ends.
                try? await Task.sleep(for: .milliseconds(500))
                finalText = nil
            }
            guard let self else { return }
            guard self.isCurrentStartup(session) else { return }
            let rawText = (finalText ?? self.partialTranscript).trimmingCharacters(in: .whitespacesAndNewlines)
            self.log.info("transcript ready \(Int(Date().timeIntervalSince(self.releasedAt) * 1000)) ms after release (\(rawText.count) chars, engine \(analyzer == nil ? "SFSpeechRecognizer" : "SpeechAnalyzer", privacy: .public))")
            guard !rawText.isEmpty else {
                ActivityLog.record(.init(kind: "dictationEmpty", app: NSWorkspace.shared.frontmostApplication?.localizedName,
                                         model: self.speechModel.rawValue,
                                         ms: Int(Date().timeIntervalSince(self.releasedAt) * 1000)))
                self.isProcessing = false
                VoiceOverlayController.shared.hide()
                self.errorMessage = "Didn't catch any speech. Check the microphone in System Settings → Sound → Input."
                self.flash("Didn't catch any speech")
                NSSound.beep()
                return
            }
            let replacedInput = Self.applyWordReplacements(rawText, replacements: self.wordReplacements)
            let aiStart = Date()
            let aiEnabled = self.aiPostProcessEnabled, tone = self.postProcessTone
            let language = LanguagePreferences.shared.voiceCode
            // Read at key-down, long finished by now; only clean-up uses it.
            let contextTask = self.screenContextTask
            let screenContext = aiEnabled ? await contextTask?.value : nil
            guard self.isCurrentStartup(session) else { return }
            let screen = screenContext?.promptBlock
            self.screenContextTask = nil
            // Clean-up must never leave the overlay stuck on "Refining…": past
            // 6 s, paste the raw transcript instead.
            let finalOutput = await withTaskGroup(of: String?.self) { group in
                group.addTask {
                    await Self.postProcessTranscript(rawText: replacedInput, aiEnabled: aiEnabled, tone: tone, language: language,
                                                     screenContext: screen)
                }
                group.addTask {
                    try? await Task.sleep(for: .seconds(6))
                    return nil
                }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first ?? replacedInput
            }
            guard self.isCurrentStartup(session) else { return }
            let finalWithReplacements = Self.applyWordReplacements(finalOutput, replacements: self.wordReplacements)
            if aiEnabled {
                // What clean-up turned into a known term is a mishearing worth remembering.
                LearnedWords.shared.observeDictation(
                    heard: replacedInput, final: finalWithReplacements,
                    terms: PersonalizationProfile.current?.recognitionVocabulary(screenTerms: screenContext?.vocabulary ?? []) ?? [])
            }
            self.log.info("AI clean-up \(self.aiPostProcessEnabled ? "\(Int(Date().timeIntervalSince(aiStart) * 1000)) ms" : "off", privacy: .public)")
            ActivityLog.record(.init(kind: "dictation", app: NSWorkspace.shared.frontmostApplication?.localizedName,
                                     tone: aiEnabled ? tone.rawValue : nil, model: self.speechModel.rawValue,
                                     before: rawText, after: finalWithReplacements,
                                     ms: Int(Date().timeIntervalSince(self.releasedAt) * 1000)))
            self.lastTranscript = finalWithReplacements
            self.partialTranscript = finalWithReplacements
            self.isProcessing = false

            // Keep the pill alive until the paste request has a defensible result.
            if self.autoInsertAtCaret {
                self.isDeliveringTranscript = true
                self.insertTranscript(finalWithReplacements, rawOriginal: rawText, session: session,
                                      releaseSnapshot: snapshotAtRelease) { [weak self] result in
                    guard let self, self.isCurrentStartup(session) else { return }
                    self.isDeliveringTranscript = false
                    self.outcome = result
                    self.log.info("delivery result \(String(describing: result), privacy: .public) \(Int(Date().timeIntervalSince(self.releasedAt) * 1000)) ms after release")
                    VoiceOverlayController.shared.dismiss(after: result == .copied ? 2.2 : 0.75)
                }
            } else {
                if self.copyDictatedToClipboard {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(finalWithReplacements, forType: .string)
                }
                self.outcome = .ready
                VoiceOverlayController.shared.dismiss(after: 0.75)
            }
        }
    }

    // MARK: - Recovery

    /// Returns dictation to a clean idle state from any failure: stops capture,
    /// drops in-flight work, clears every flag and hides the pill. The next
    /// press always starts fresh.
    func recover(reason: String, notice message: String? = nil) {
        log.error("recovering: \(reason, privacy: .public)")
        startupState.invalidate()                       // invalidate any start in flight
        (analyzerEngine as? LocalSpeechEngine)?.cancel()
        if #available(macOS 26.0, *), let engine = analyzerEngine as? SpeechAnalyzerEngine {
            engine.invalidate()
            Task { await engine.cancel() }
        }
        analyzerEngine = nil
        tearDownAudioEngine()
        recognitionTask?.cancel()
        recognitionTask = nil
        isRecording = false
        isProcessing = false
        isDeliveringTranscript = false
        releaseTargetLatch.reset()
        indicatorPending = false
        heldByGesture = false
        isDownloadingModel = false
        audioLevel = 0.0
        stopWatchdog()
        if let message {
            flash(message)
        } else {
            VoiceOverlayController.shared.hide()
        }
    }

    /// Shows `message` in the dictation pill for a few seconds.
    func flash(_ message: String) {
        notice = message
        outcome = nil
        VoiceOverlayController.shared.show()
        noticeHideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if !self.isRecording && !self.isProcessing { VoiceOverlayController.shared.hide() }
        }
        noticeHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    private func startWatchdog() {
        stateSince = Date()
        missedReleaseTicks = 0
        guard watchdog == nil else { return }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.watchdogTick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
    }

    private func stopWatchdog() {
        watchdog?.invalidate()
        watchdog = nil
    }

    private var phase: String {
        isStarting ? "starting" : isRecording ? "recording" : isProcessing ? "processing" : "idle"
    }
    private var lastPhase = "idle"

    /// Safety net while a dictation is active (runs every 0.25 s).
    private func watchdogTick() {
        let current = phase
        if current != lastPhase {
            lastPhase = current
            stateSince = Date()
        }
        let elapsed = Date().timeIntervalSince(stateSince)
        switch current {
        case "idle":
            stopWatchdog()
        case "starting" where elapsed > Self.maxStuckDuration && !isDownloadingModel:
            recover(reason: "start stuck for \(Int(elapsed)) s", notice: "Dictation couldn't start · try again")
        case "processing" where elapsed > Self.maxStuckDuration:
            recover(reason: "processing stuck for \(Int(elapsed)) s", notice: "Dictation got stuck · reset, try again")
        case "recording" where elapsed > Self.maxRecordingDuration:
            log.error("recording hit the \(Int(Self.maxRecordingDuration)) s limit; finishing")
            stopRecordingAndFinalize()
        default:
            break
        }
        // Hold-to-talk whose release was missed (e.g. a password field blocks
        // key events): once no Command key is down, end it so the mic can't
        // stay on. Requires ~0.5 s of "released" to avoid races with key-up.
        guard heldByGesture, isRecording || isStarting || indicatorPending else {
            missedReleaseTicks = 0
            return
        }
        if CGEventSource.flagsState(.hidSystemState).contains(.maskCommand) {
            missedReleaseTicks = 0
            return
        }
        missedReleaseTicks += 1
        guard missedReleaseTicks >= 2 else { return }
        missedReleaseTicks = 0
        log.error("Right ⌘ release was missed; ending the dictation")
        if indicatorPending {
            cancelSpeculativeRecording()
        } else if isRecording {
            stopRecordingAndFinalize()
        } else {
            stopAfterStart = true
        }
    }

    /// Visual check only (`LOKI_PREVIEW_VOICE_OVERLAY=1`): shows the overlay
    /// listening to simulated speech. Never opens the microphone or inserts.
    func startOverlayPreview() {
        isRecording = true
        partialTranscript = "Tell Sarah the PAPI deploy is done and the ETA build is green"
        VoiceOverlayController.shared.show()
        let start = Date()
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                let t = Date().timeIntervalSince(start)
                // Syllable-like bursts with pauses, roughly like speech.
                let burst = max(0, sin(t * 7)) * (0.5 + 0.5 * sin(t * 1.3))
                self?.audioLevel = Float(min(1, 0.08 + 0.85 * burst))
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    public func cancelRecording() {
        startupState.invalidate()                       // invalidate starts across every await
        (analyzerEngine as? LocalSpeechEngine)?.cancel()
        if #available(macOS 26.0, *), let engine = analyzerEngine as? SpeechAnalyzerEngine {
            engine.invalidate()
            Task { await engine.cancel() }
        }
        analyzerEngine = nil
        tearDownAudioEngine()
        recognitionTask?.cancel()
        recognitionTask = nil
        isRecording = false
        isProcessing = false
        isDeliveringTranscript = false
        releaseTargetLatch.reset()
        heldByGesture = false
        isDownloadingModel = false
        indicatorPending = false
        screenContextTask?.cancel()
        screenContextTask = nil
        partialTranscript = ""
        audioLevel = 0.0
        VoiceOverlayController.shared.hide()
    }

    private func tearDownAudioEngine() {
        if let configChangeObserver {
            NotificationCenter.default.removeObserver(configChangeObserver)
        }
        configChangeObserver = nil
        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            if engine.isRunning {
                engine.stop()
            }
        }
        recognitionRequest?.endAudio()
        audioEngine = nil
        recognitionRequest = nil
    }

    // MARK: - Post-Processing & Insertion (Pure / Testable Helpers)

    /// Post-processes raw dictated speech with the active local AI model when
    /// `aiEnabled` is true. Always preserves the raw dictation if AI returns
    /// blank text or throws.
    public static func postProcessTranscript(
        rawText: String,
        aiEnabled: Bool,
        tone: TonePreset,
        language: String? = nil,
        screenContext: String? = nil,
        rephraser: ((String, TonePreset) async throws -> String)? = nil
    ) async -> String {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, aiEnabled else { return trimmed }
        // Hesitation sounds are noise, not words: drop them in code so the model
        // can't keep them or read "um" as an acronym ("the UM team", ISSUE-016).
        let input = stripHesitations(trimmed)
        guard !input.isEmpty else { return trimmed }
        // A few words can only get worse: "Hello" came back as a chatbot reply
        // ("What can I help with?"). Skip the model for very short dictation.
        guard input.split(whereSeparator: \.isWhitespace).count > 3 else { return input }

        do {
            let rawRewrite: String
            if let rephraser {
                rawRewrite = try await rephraser(input, tone)
            } else {
                rawRewrite = try await MLXClient.shared.rephrase(text: input, tone: tone, language: language,
                                                                 screenContext: screenContext, personalization: .voice)
            }
            let cleaned = SuggestionsViewModel.sanitizedGeneratedText(rawRewrite, original: input)
            return isFaithfulCleanup(cleaned, of: input) ? cleaned : trimmed
        } catch {
            return trimmed
        }
    }

    /// The frontmost app's screen text, read off the main thread. Nil for Loki
    /// itself and for apps the user turned Loki off in.
    private static func readScreenContext() -> Task<ScreenContext?, Never>? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              AppFilterStore.shared.isAppEnabled(bundleId: app.bundleIdentifier) else { return nil }
        let pid = app.processIdentifier
        return Task.detached(priority: .userInitiated) {
            let start = Date()
            let context = ScreenContextReader.capture(pid: pid)
            Logger(subsystem: "com.uday.loki", category: "voice").info(
                "screen context: \(context?.text.count ?? 0) chars, \(context?.vocabulary.count ?? 0) terms in \(Int(Date().timeIntervalSince(start) * 1000)) ms")
            return context
        }
    }

    /// Speech recognizer for a language code (nil = system language), using the
    /// user's region when it has that variant ("en" in Singapore → en-SG).
    static func recognizer(for code: String?) -> SFSpeechRecognizer? {
        guard let code else {
            return SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        }
        let region = Locale.current.region?.identifier ?? "US"
        return SFSpeechRecognizer(locale: Locale(identifier: "\(code)-\(region)"))
            ?? SFSpeechRecognizer(locale: Locale(identifier: code))
            ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    }

    /// Clean-up only removes fillers and fixes grammar; it never adds
    /// sentences. A result much longer than the dictation is the model
    /// answering instead of cleaning up, so the raw words win.
    nonisolated static func isFaithfulCleanup(_ cleaned: String, of input: String) -> Bool {
        let outWords = cleaned.split(whereSeparator: \.isWhitespace).count
        let inWords = input.split(whereSeparator: \.isWhitespace).count
        return outWords > 0 && Double(outWords) <= Double(inWords) * 1.5 + 3
    }

    /// Removes standalone hesitation sounds (um, uh, erm, uhm, hmm) with any
    /// comma that follows them. Ambiguous fillers ("like", "you know") are left
    /// to the AI, which can tell them apart from real words.
    nonisolated static func stripHesitations(_ text: String) -> String {
        let pattern = #"(?i)(?<![\p{L}\p{N}'-])(?:um+|uh+|erm+|uhm+|hmm+)(?![\p{L}\p{N}'-])[,.]?"#
        return text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+([,.!?])"#, with: "$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Computes a normalized `0.0 ... 1.0` RMS audio level from a PCM buffer,
    /// float or Int16: SpeechAnalyzer hands over 16 kHz Int16 audio, and a
    /// float-only read gave 0 for every buffer (a flat meter while talking).
    nonisolated public static func normalizedAudioLevel(from buffer: AVAudioPCMBuffer) -> Float {
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return 0 }

        var sum: Float = 0
        if let channelData = buffer.floatChannelData?[0] {
            for i in 0..<frameLength {
                let sample = channelData[i]
                sum += sample * sample
            }
        } else if let channelData = buffer.int16ChannelData?[0] {
            let stride = buffer.stride                 // interleaved: channel 0 every `stride` samples
            for i in 0..<frameLength {
                let sample = Float(channelData[i * stride]) / Float(Int16.max)
                sum += sample * sample
            }
        } else {
            return 0
        }
        let rms = sqrt(sum / Float(frameLength))
        let scaled = min(1.0, max(0.0, rms * 8.0))
        return scaled
    }

    /// Applies user-configured word/phrase replacements on word boundaries,
    /// case-insensitively ("cloud coat" -> "Claude Code", "low-key" -> "Loki").
    nonisolated public static func applyWordReplacements(_ text: String, replacements: [WordReplacement]) -> String {
        guard !text.isEmpty, !replacements.isEmpty else { return text }
        var out = text
        for rule in replacements {
            let heard = rule.heard.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !heard.isEmpty else { continue }
            let escaped = NSRegularExpression.escapedPattern(for: heard)
            let pattern = "(?i)(?<![\\p{L}\\p{N}])\(escaped)(?![\\p{L}\\p{N}])"
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(out.startIndex..., in: out)
                let template = NSRegularExpression.escapedTemplate(for: rule.replacement)
                out = regex.stringByReplacingMatches(in: out, range: range, withTemplate: template)
            }
        }
        return out
    }

    /// Adds a leading or trailing space when inserting `text` immediately adjacent
    /// to existing words or sentence punctuation at the caret.
    nonisolated public static func applySmartSpacing(
        _ text: String,
        precedingChar: Character?,
        followingChar: Character?
    ) -> String {
        guard !text.isEmpty else { return text }
        var out = text
        if let prev = precedingChar, !prev.isWhitespace,
           let first = out.first, (first.isLetter || first.isNumber) {
            if prev.isLetter || prev.isNumber || ".,!?;:)]}".contains(prev) {
                out = " " + out
            }
        }
        if let next = followingChar, (next.isLetter || next.isNumber),
           let last = out.last, !last.isWhitespace {
            out += " "
        }
        return out
    }

    /// Stages `text` and reports only what the paste path can verify.
    private func insertTranscript(_ text: String, rawOriginal: String, session: Int,
                                  releaseSnapshot: VoiceReleaseSnapshot?,
                                  completion: @escaping @MainActor (Outcome) -> Void) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            completion(.ready)
            return
        }
        let destination = releaseSnapshot?.target
        var toInsert = text
        if smartSpacingEnabled, let full = destination?.sourceValue,
           let range = destination?.selection {
            let ns = full as NSString
            let loc = max(0, min(range.location, ns.length))
            let prev: Character? = loc > 0 ? Character(UnicodeScalar(ns.character(at: loc - 1)) ?? " ") : nil
            let next: Character? = loc < ns.length ? Character(UnicodeScalar(ns.character(at: loc)) ?? " ") : nil
            toInsert = Self.applySmartSpacing(toInsert, precedingChar: prev, followingChar: next)
        }
        HistoryStore.shared.add(
            originalText: rawOriginal,
            convertedText: toInsert,
            tone: aiPostProcessEnabled ? postProcessTone : .fixAndPolish,
            appName: destination?.applicationName,
            dictated: true
        )
        // Keep the transcript available if no editable field was captured.
        let confident = destination?.element != nil && destination?.sourceValue != nil && destination?.selection != nil
        let releaseChangeCount = releaseSnapshot?.pasteboardChangeCount
        let keep = Self.shouldKeepVoiceTranscriptOnClipboard(
            hasVerifiedField: confident,
            copyPreference: copyDictatedToClipboard,
            releaseChangeCount: releaseChangeCount,
            currentChangeCount: NSPasteboard.general.changeCount
        )
        let accessibility = AccessibilityService.shared
        let isStillAllowed: @MainActor () -> Bool = { [weak self] in
            guard let self else { return false }
            return Self.shouldPublishDeliveryOutcome(enabled: self.isEnabled,
                                                      currentSession: self.startupState.sessionID,
                                                      deliverySession: session)
        }
        guard let destination else {
            let keepWithoutTarget = Self.shouldKeepVoiceTranscriptOnClipboard(
                hasVerifiedField: false,
                copyPreference: copyDictatedToClipboard,
                releaseChangeCount: releaseChangeCount,
                currentChangeCount: NSPasteboard.general.changeCount
            )
            guard keepWithoutTarget else {
                completion(.saved)
                return
            }
            let copied = accessibility.copyTextToClipboard(
                toInsert,
                onlyIfChangeCount: copyDictatedToClipboard ? nil : releaseChangeCount
            )
            completion(copied ? .copied : .saved)
            return
        }
        if let target = accessibility.verifiedVoicePasteTarget(from: destination, text: toInsert) {
            let isQuickSendStillAllowed: @MainActor () -> Bool = { [weak self] in
                guard let self else { return false }
                return Self.shouldPostQuickSendReturn(enabled: self.isEnabled,
                                                      quickSendEnabled: self.quickSendReturn,
                                                      currentSession: self.startupState.sessionID,
                                                      receiptSession: session)
            }
            accessibility.pasteViaClipboardVerified(text: toInsert, keepOnClipboard: keep,
                                                     target: target, isStillAllowed: isStillAllowed) { paste, receipt in
                guard isStillAllowed() else { return }
                completion(Self.outcome(for: paste, exactReadback: receipt != nil))
                if self.quickSendReturn, let receipt, isQuickSendStillAllowed() {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                        guard isQuickSendStillAllowed() else { return }
                        _ = accessibility.postQuickSendReturn(for: receipt,
                                                              isStillAllowed: isQuickSendStillAllowed)
                    }
                }
            }
        } else if confident {
            if keep {
                accessibility.copyTextToClipboard(toInsert)
                completion(.copied)
            } else {
                completion(.saved)
            }
        } else {
            accessibility.pasteVoiceTranscript(toInsert, keepOnClipboard: keep, target: destination,
                                                preserveClipboardIfUnchangedSince: copyDictatedToClipboard
                                                    ? nil : releaseSnapshot?.pasteboardChangeCount,
                                                isStillAllowed: isStillAllowed) { paste in
                guard isStillAllowed() else { return }
                completion(Self.outcome(for: paste, exactReadback: false))
            }
        }
    }
}
