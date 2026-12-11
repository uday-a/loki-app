@preconcurrency import AVFoundation
import CoreAudio
import AudioToolbox
import Foundation
import os
@preconcurrency import Speech

/// Dictation through Apple's SpeechAnalyzer + SpeechTranscriber (macOS 26+):
/// fully on-device, downloads its language model on first use, and needs no
/// Siri/Dictation setting. `SpeechToTextService` falls back to
/// `SFSpeechRecognizer` on older macOS or when a language is unsupported.
@available(macOS 26.0, *)
@MainActor
final class SpeechAnalyzerEngine {
    enum EngineError: LocalizedError {
        case unsupportedLocale, noAudioFormat
        var errorDescription: String? {
            switch self {
            case .unsupportedLocale: return "SpeechAnalyzer does not support this language."
            case .noAudioFormat: return "No audio format is available for speech analysis."
            }
        }
    }

    /// Audio capture on its own queue, bound to one microphone (see
    /// MicrophoneCapture for why this is not AVAudioEngine).
    private var capture: MicrophoneCapture?
    private let buffersSent = BufferCounter()
    private let log = Logger(subsystem: "com.uday.loki", category: "voice")
    private var analyzer: SpeechAnalyzer?
    private var isCancelled = false
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Never>?
    private var finalized = ""
    private var volatile = ""

    /// The chosen mic's unique ID; empty means the system default input.
    var microphoneID = ""
    /// Screen text read at key-down; its names and terms bias recognition.
    var screenContext: Task<ScreenContext?, Never>?

    /// Called on the main actor with the full transcript so far.
    var onText: ((String) -> Void)?
    /// Called on the main actor with the microphone level 0...1.
    var onLevel: (@MainActor @Sendable (Float) -> Void)?

    // Per-language work done once, not on every press: the locale lookup,
    // the model install check, and the audio format all cost a round-trip to
    // the speech service.
    private static var localeCache: [String: Locale?] = [:]
    private static var assetsReady: Set<String> = []
    private static var formatCache: [String: AVAudioFormat] = [:]

    /// Keeps the speech model loaded between presses so starts are instant.
    private static let options = SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .processLifetime)

    /// A SpeechTranscriber locale for `code` (nil = system language), or nil
    /// when SpeechAnalyzer cannot transcribe it (caller falls back).
    static func supportedLocale(for code: String?) async -> Locale? {
        let key = code ?? "auto"
        if let cached = localeCache[key] { return cached }
        let resolved = await resolveLocale(for: code)
        localeCache[key] = resolved
        return resolved
    }

    private static func resolveLocale(for code: String?) async -> Locale? {
        guard SpeechTranscriber.isAvailable else { return nil }
        let wanted: Locale
        if let code {
            let region = Locale.current.region?.identifier ?? "US"
            wanted = Locale(identifier: "\(code)-\(region)")
        } else {
            wanted = Locale.current
        }
        return await SpeechTranscriber.supportedLocale(equivalentTo: wanted)
    }

    /// Loads the model and finishes the per-language checks ahead of the first
    /// press (called at launch), so the first dictation doesn't wait either.
    static func prewarm(code: String?) async {
        guard let locale = await supportedLocale(for: code) else { return }
        let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        guard (try? await ensureAssets(for: transcriber, locale: locale, onModelDownload: {})) != nil,
              let format = await audioFormat(for: transcriber, locale: locale) else { return }
        try? await SpeechAnalyzer(modules: [transcriber], options: options).prepareToAnalyze(in: format)
    }

    private static func ensureAssets(for transcriber: SpeechTranscriber, locale: Locale, onModelDownload: () -> Void) async throws {
        guard !assetsReady.contains(locale.identifier) else { return }
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            onModelDownload()
            try await request.downloadAndInstall()
        }
        assetsReady.insert(locale.identifier)
    }

    private static func audioFormat(for transcriber: SpeechTranscriber, locale: Locale) async -> AVAudioFormat? {
        if let cached = formatCache[locale.identifier] { return cached }
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
        formatCache[locale.identifier] = format
        return format
    }

    /// Starts listening. The microphone opens first and its audio is buffered
    /// while the analyzer gets ready, so nothing said right after the press is
    /// lost and there is no wait. `onMicReady` fires as soon as audio flows;
    /// `onModelDownload` fires once if the language model must be downloaded.
    func start(locale: Locale, onMicReady: () -> Void, onModelDownload: () -> Void) async throws {
        let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        guard let format = await Self.audioFormat(for: transcriber, locale: locale) else {
            throw EngineError.noAudioFormat
        }
        try Task.checkCancellation()
        guard !isCancelled else { throw CancellationError() }
        let (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        inputContinuation = continuation
        buffersSent.reset()
        let counter = buffersSent
        let levelHandler = onLevel
        let capture = MicrophoneCapture(targetFormat: format, preferredID: microphoneID) { buffer in
            // Capture queue: hand audio to the analyzer; only the meter hops to main.
            continuation.yield(AnalyzerInput(buffer: buffer))
            if counter.increment() % 3 == 0 {
                let level = SpeechToTextService.normalizedAudioLevel(from: buffer)
                Task { @MainActor in levelHandler?(level) }
            }
        }
        self.capture = capture
        try await capture.start()
        guard !isCancelled else {
            capture.cancel()
            throw CancellationError()
        }
        onMicReady()

        try await Self.ensureAssets(for: transcriber, locale: locale, onModelDownload: onModelDownload)
        guard !isCancelled else { throw CancellationError() }
        let analyzer = SpeechAnalyzer(modules: [transcriber], options: Self.options)
        let profile = PersonalizationProfile.current
        await setVocabulary(profile?.recognitionVocabulary() ?? [], on: analyzer)
        guard !isCancelled else { throw CancellationError() }

        // Subscribe to results before starting: audio is already buffered, so
        // the analyzer emits results immediately and a late subscriber missed
        // them all (every transcript came back empty).
        finalized = ""
        volatile = ""
        // Results are read off the main actor; only applying text hops to it.
        resultsTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                for try await result in transcriber.results {
                    let text = String(result.text.characters)
                    let isFinal = result.isFinal
                    await MainActor.run {
                        guard let self else { return }
                        if isFinal {
                            self.finalized += text
                            self.volatile = ""
                        } else {
                            self.volatile = text
                        }
                        self.onText?(self.transcript)
                    }
                }
            } catch {
                // Analysis ended (finished or cancelled); the transcript so far stands.
            }
        }
        try await analyzer.start(inputSequence: stream)
        guard !isCancelled else {
            await analyzer.cancelAndFinishNow()
            throw CancellationError()
        }
        self.analyzer = analyzer
        addScreenVocabulary(to: analyzer, profile: profile)

    }

    /// Adds on-screen names to the personal vocabulary once they are read.
    /// Never awaited by `start`: a slow or hung app can't delay dictation.
    private func addScreenVocabulary(to analyzer: SpeechAnalyzer, profile: PersonalizationProfile?) {
        guard let contextTask = screenContext else { return }
        Task {
            guard let screenTerms = await contextTask.value?.vocabulary, !screenTerms.isEmpty else { return }
            let words = profile?.recognitionVocabulary(screenTerms: screenTerms) ?? screenTerms
            await setVocabulary(words, on: analyzer)
        }
    }

    private func setVocabulary(_ words: [String], on analyzer: SpeechAnalyzer) async {
        guard !words.isEmpty else { return }
        let context = AnalysisContext()
        context.contextualStrings[.general] = words
        do {
            try await analyzer.setContext(context)
            log.info("vocabulary hints: \(words.count) terms")
        } catch {
            log.error("vocabulary hints rejected")
        }
    }

    var transcript: String {
        (finalized + volatile).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Stops the microphone, lets the analyzer finalize the last words, and
    /// returns the complete transcript.
    func finish() async -> String {
        capture?.stop()
        log.info("audio buffers sent to analyzer: \(self.buffersSent.value) from \(self.capture?.deviceName ?? "none", privacy: .public)")
        inputContinuation?.finish()
        inputContinuation = nil
        let analyzer = self.analyzer, results = resultsTask
        let finalizing = Task {
            try? await analyzer?.finalizeAndFinishThroughEndOfInput()
            await results?.value
        }
        // Finalizing could hang when released right as the analyzer became
        // ready, leaving the overlay stuck on "Refining…". Never wait more
        // than 2 s: cancel and keep what was transcribed.
        if await Self.waitOrTimeOut(finalizing, seconds: 2) {
            await analyzer?.cancelAndFinishNow()
            results?.cancel()
        }
        self.analyzer = nil
        resultsTask = nil
        return transcript
    }

    /// Returns true if `task` did not finish within `seconds`.
    private static func waitOrTimeOut(_ task: Task<Void, Never>, seconds: Double) async -> Bool {
        await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            Task { await task.value; once.resume(false) }
            Task { try? await Task.sleep(for: .seconds(seconds)); once.resume(true) }
        }
    }

    func cancel() async {
        invalidate()
        await analyzer?.cancelAndFinishNow()
        resultsTask?.cancel()
        analyzer = nil
        resultsTask = nil
    }

    /// Immediately closes capture and input so a pending start cannot outlive
    /// the service session while asynchronous analyzer cleanup is scheduled.
    func invalidate() {
        isCancelled = true
        capture?.cancel()
        inputContinuation?.finish()
        inputContinuation = nil
    }

}

/// Thread-safe count of audio buffers delivered (diagnostics + meter pacing).
final class BufferCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func reset() { lock.withLock { count = 0 } }
    @discardableResult func increment() -> Int { lock.withLock { count += 1; return count } }
}

/// Converts microphone buffers to the analyzer's format on the audio thread.
final class BufferConverter: @unchecked Sendable {
    private let converter: AVAudioConverter?
    private let target: AVAudioFormat
    /// Buffers delivered (diagnostics); written on the audio thread only.
    var sent = 0

    init(from source: AVAudioFormat, to target: AVAudioFormat) {
        self.target = target
        converter = source == target ? nil : AVAudioConverter(from: source, to: target)
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let converter else { return buffer }
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var consumed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil && output.frameLength > 0 ? output : nil
    }
}

/// Resumes a continuation exactly once (first of the finish / timeout race).
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?

    init(_ continuation: CheckedContinuation<Bool, Never>) {
        self.continuation = continuation
    }

    func resume(_ value: Bool) {
        lock.lock()
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume(returning: value)
    }
}

/// Points an AVAudioEngine at a chosen microphone instead of the system
/// default input.
enum MicrophoneSelector {
    /// The connected device with this unique ID, or nil.
    static func device(uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var cfUID = uid as CFString
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafePointer(to: &cfUID) {
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                       UInt32(MemoryLayout<CFString>.size), $0, &size, &device)
        }
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    /// Selects the mic with this unique ID on `engine`'s input node; false
    /// if it is not connected (the engine stays on the system default).
    @discardableResult
    static func use(uid: String, on engine: AVAudioEngine) -> Bool {
        guard var device = device(uid: uid), let unit = engine.inputNode.audioUnit else { return false }
        return AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                    &device, UInt32(MemoryLayout<AudioDeviceID>.size)) == noErr
    }

    /// Name of the device `engine`'s input node is actually recording from.
    static func currentDeviceName(of engine: AVAudioEngine) -> String {
        guard let unit = engine.inputNode.audioUnit else { return "unknown" }
        var device: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, &size) == noErr
        else { return "unknown" }
        var address = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var nameSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &nameSize, &name) == noErr, let name
        else { return "device \(device)" }
        return name.takeRetainedValue() as String
    }
}
