@preconcurrency import AVFoundation
import FluidAudio
import Foundation
import Observation
import os

/// The model that turns dictation into text, chosen on the Models page.
public enum SpeechModel: String, CaseIterable, Identifiable, Sendable {
    case apple
    /// moondream's post-training of NVIDIA Parakeet TDT v3: more accurate than v3 at the same speed.
    case parakeetUltra
    /// Conway Research's post-training of v3 for dictation: drops fillers, false starts and repeats.
    case bark3Clean

    public var id: String { rawValue }

    /// Offered on the Models page. Bark stays for the quality eval: it was less
    /// accurate than Parakeet Ultra.
    static let listed: [SpeechModel] = [.apple, .parakeetUltra]

    var name: String {
        switch self {
        case .apple: "Apple speech"
        case .parakeetUltra: "Parakeet Ultra"
        case .bark3Clean: "Bark 3.0 Clean"
        }
    }

    var detail: String {
        switch self {
        case .apple: "Built into macOS. Text appears while you speak, many languages, and names on screen help it spell."
        case .parakeetUltra: "NVIDIA's Parakeet, further trained for accuracy. English. Text appears after you stop speaking."
        case .bark3Clean: "Parakeet trained for dictation: leaves out ums, false starts and repeated words. English."
        }
    }

    var storage: String {
        switch self {
        case .apple: "Built-in (0 GB)"
        case .parakeetUltra: "630 MB"
        case .bark3Clean: "410 MB"
        }
    }

    var asrVersion: AsrModelVersion? {
        switch self {
        case .parakeetUltra: .ultra
        case .bark3Clean: .bark3Clean
        case .apple: nil
        }
    }

    /// FluidAudio's own cache.
    var directory: URL? {
        asrVersion.map { AsrModels.defaultCacheDirectory(for: $0) }
    }

    var isDownloaded: Bool {
        guard let asrVersion, let directory else { return true }    // Apple speech is built in
        return AsrModels.modelsExist(at: directory, version: asrVersion)
    }
}

/// Dictation through a downloaded Parakeet-family model. It
/// transcribes the whole recording at once, after release: no live text while
/// speaking and no screen-vocabulary hints.
///
/// English only: these models pick the language themselves. `language: .english`
/// keeps output in Latin script; it cannot stop French speech coming out as French.
@MainActor
final class LocalSpeechEngine {
    private static let log = Logger(subsystem: "com.uday.loki", category: "voice")
    nonisolated static let sampleRate = 16_000
    /// Loaded once per model and kept, so only the first dictation waits.
    private static var loading: [SpeechModel: Task<Transcriber, Error>] = [:]

    let model: SpeechModel
    private var capture: MicrophoneCapture?
    private var isCancelled = false
    private let samples = SampleStore()

    var microphoneID = ""
    var onLevel: (@MainActor @Sendable (Float) -> Void)?

    init(model: SpeechModel) {
        self.model = model
    }

    /// A loaded model, ready to transcribe 16 kHz mono audio.
    final class Transcriber: @unchecked Sendable {
        private let run: @Sendable ([Float]) async throws -> String
        init(run: @escaping @Sendable ([Float]) async throws -> String) { self.run = run }
        func transcribe(_ audio: [Float]) async throws -> String {
            var audio = audio
            // Parakeet refuses clips under a second: pad a short one with silence.
            if audio.count < LocalSpeechEngine.sampleRate {
                audio += [Float](repeating: 0, count: LocalSpeechEngine.sampleRate - audio.count)
            }
            return try await run(audio).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Drops a loaded model (its files are being deleted).
    static func unload(_ model: SpeechModel) {
        loading[model]?.cancel()
        loading[model] = nil
    }

    /// Drops every loaded speech model (the load-cost eval reloads it).
    static func unloadAll() {
        loading.values.forEach { $0.cancel() }
        loading = [:]
    }

    static func transcriber(for model: SpeechModel) async throws -> Transcriber {
        if let task = loading[model] { return try await task.value }
        let task = Task { try await load(model) }
        loading[model] = task
        do {
            return try await task.value
        } catch {
            loading[model] = nil        // a failed load can be tried again
            throw error
        }
    }

    private static func load(_ model: SpeechModel) async throws -> Transcriber {
        guard let version = model.asrVersion else { throw CocoaError(.fileNoSuchFile) }
        let models = try await AsrModels.downloadAndLoad(version: version)
        let manager = AsrManager(config: .default)
        try await manager.loadModels(models)
        return Transcriber { audio in
            var state = TdtDecoderState.make(decoderLayers: version.decoderLayers)
            return try await manager.transcribe(audio, decoderState: &state, language: .english).text
        }
    }

    /// Opens the microphone, then loads the model (a Parakeet-family model downloads the first time).
    func start(onMicReady: () -> Void, onModelDownload: () -> Void) async throws {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(Self.sampleRate),
                                   channels: 1, interleaved: false)!
        let store = samples
        let levelHandler = onLevel
        let capture = MicrophoneCapture(targetFormat: format, preferredID: microphoneID) { buffer in
            guard let channel = buffer.floatChannelData?[0] else { return }
            let count = store.append(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
            if count % 3 == 0 {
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
        if !model.isDownloaded { onModelDownload() }
        _ = try await Self.transcriber(for: model)
        guard !isCancelled else { throw CancellationError() }
    }

    /// Stops the microphone and transcribes everything that was recorded.
    func finish() async -> String {
        capture?.stop()
        let audio = samples.take()
        guard !audio.isEmpty else { return "" }
        do {
            let started = Date()
            let text = try await Self.transcriber(for: model).transcribe(audio)
            Self.log.info("\(self.model.rawValue, privacy: .public): \(audio.count / Self.sampleRate) s of audio in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
            return text
        } catch {
            Self.log.error("\(self.model.rawValue, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return ""
        }
    }

    func cancel() {
        isCancelled = true
        capture?.cancel()
        _ = samples.take()
    }
}

/// Recorded audio, appended on the capture queue and taken once on the main actor.
private final class SampleStore: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    private var buffers = 0

    /// Returns how many buffers have arrived (paces the level meter).
    func append(_ chunk: UnsafeBufferPointer<Float>) -> Int {
        lock.withLock {
            samples.append(contentsOf: chunk)
            buffers += 1
            return buffers
        }
    }

    func take() -> [Float] {
        lock.withLock {
            defer { samples = []; buffers = 0 }
            return samples
        }
    }
}

/// Download state of the speech models for the Models page.
@Observable
@MainActor
final class SpeechModelStore {
    static let shared = SpeechModelStore()

    private(set) var downloaded: Set<SpeechModel> = Set(SpeechModel.allCases.filter(\.isDownloaded))
    /// 0...1 while downloading.
    private(set) var progress: [SpeechModel: Double] = [:]
    private(set) var errors: [SpeechModel: String] = [:]
    var confirmingDelete: SpeechModel?
    private var tasks: [SpeechModel: Task<Void, Never>] = [:]

    func download(_ model: SpeechModel) {
        guard tasks[model] == nil, let version = model.asrVersion else { return }
        progress[model] = 0
        errors[model] = nil
        tasks[model] = Task {
            do {
                _ = try await AsrModels.download(version: version) { update in
                    Task { @MainActor in
                        if SpeechModelStore.shared.progress[model] != nil {
                            SpeechModelStore.shared.progress[model] = update.fractionCompleted
                        }
                    }
                }
            } catch {
                if !Task.isCancelled { errors[model] = "Download failed · \(error.localizedDescription)" }
            }
            progress[model] = nil
            tasks[model] = nil
            if model.isDownloaded { downloaded.insert(model) }
        }
    }

    func cancelDownload(_ model: SpeechModel) {
        tasks[model]?.cancel()
    }

    /// Switches dictation back to Apple speech if needed, then removes the files.
    func delete(_ model: SpeechModel) {
        confirmingDelete = nil
        if SpeechToTextService.shared.speechModel == model { SpeechToTextService.shared.speechModel = .apple }
        LocalSpeechEngine.unload(model)
        if let directory = model.directory { try? FileManager.default.removeItem(at: directory) }
        downloaded.remove(model)
    }
}
