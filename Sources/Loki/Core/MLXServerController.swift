import Foundation
import LokiModelKit
import os

/// Runs the local Gemma model in Loki's own model process (`LokiModel`, mlx-swift on
/// the GPU): no Python, no port. It starts on first use (typing, a selection, a
/// rewrite) and is ended after `idleTimeout` unused, so all of the model's memory
/// goes back to macOS, and a GPU failure can't take Loki down.
@MainActor
public final class MLXServerController {
    public static let shared = MLXServerController()
    private static let log = Logger(subsystem: "com.uday.loki", category: "model")
    /// Built next to Loki: Contents/MacOS in the app, .build/<config> from source.
    private static let helperURL = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("LokiModel")

    /// The model process while loading or loaded; nil while asleep.
    private var model: ModelProcess?
    /// `model` finished loading and answers.
    private var modelReady = false
    private var loadedModelId: String?
    private var loadingModelId: String?
    /// Bumped by every stop, so a load that finishes after a stop or a newer load is thrown away.
    private var loadID = 0
    private(set) var restartGeneration = 0

    nonisolated static var isRunningUnderTests: Bool {
        let env = ProcessInfo.processInfo.environment
        if env["XCTestConfigurationFilePath"] != nil || env["SWIFT_TESTING_ENABLED"] != nil { return true }
        let proc = ProcessInfo.processInfo.processName.lowercased()
        if proc.contains("xctest") || proc.contains("swift-test") || proc.contains("swiftpm-testing-helper")
            || proc.hasSuffix("packageTests") { return true }
        // Xcode's toolchain runs `swift test` as swiftpm-testing-helper --test-bundle-path …/LokiTests.xctest/…
        return Bundle.main.bundlePath.hasSuffix(".xctest") || CommandLine.arguments.contains { $0.contains(".xctest") }
    }

    private init() {}

    /// Loads `modelId` unless it's loaded or loading. With Apple Intelligence
    /// selected (or the model not downloaded) our model is unloaded instead.
    public func ensureRunning(modelId: String) {
        if modelId == ModelInfo.appleIntelligenceId || !ModelManager.shared.downloadedModelIds.contains(modelId) {
            if modelId != ModelInfo.appleIntelligenceId {
                ModelManager.shared.activeModelId = ModelInfo.appleIntelligenceId
            }
            stopOwnedServer()
            return
        }
        guard loadedModelId != modelId, loadingModelId != modelId else { return }
        load(modelId)
    }

    /// Unloads the model and loads `modelId` fresh.
    public func restart(modelId: String) {
        restartGeneration &+= 1
        stopOwnedServer()
        ensureRunning(modelId: modelId)
    }

    /// Only Writing and Voice AI polish talk to Gemma; with both off the
    /// model's ~2.9 GB isn't worth holding.
    nonisolated static func isNeeded(writingEnabled: Bool, voiceEnabled: Bool, voicePolish: Bool) -> Bool {
        writingEnabled || (voiceEnabled && voicePolish)
    }

    var isNeeded: Bool {
        let stt = SpeechToTextService.shared
        return Self.isNeeded(writingEnabled: WritingModule.isEnabled, voiceEnabled: stt.isEnabled,
                             voicePolish: stt.aiPostProcessEnabled)
    }

    /// Unloads the model when nothing needs it, and makes sure it's loaded when
    /// something used it lately or "Free memory when unused" is off (otherwise
    /// launch and wake leave a sleeping model asleep).
    /// Call whenever Writing, Voice or Voice AI polish is switched.
    public func syncWithDemand() {
        if !isNeeded {
            stopOwnedServer()
        } else if shouldRun {
            ensureRunning(modelId: ModelManager.shared.activeModelId)
        }
        Task { await EngineStatus.shared.refresh() }
    }

    // MARK: - Asleep while unused

    /// The default wait before an unused model is unloaded to free its memory;
    /// the Models page can change it (`ModelManager.idleTimeout`, 30 s to 15 min).
    /// Typing in a text field, selecting text, dictating with cleanup or any
    /// rewrite counts as use and loads it again.
    nonisolated static let idleTimeout: TimeInterval = 600
    /// How long a rewrite waits for a sleeping model to load.
    nonisolated static let wakeTimeout: TimeInterval = 45

    private var lastUsedAt: Date = .distantPast

    /// From the start of a load until the model has answered once: the first
    /// answer sets up the GPU (several seconds), so the load ends with a one-token warm-up.
    private var isWarming = false {
        didSet { EngineStatus.shared.isWaking = isWarming }
    }

    nonisolated static func isIdle(lastUsedAt: Date, now: Date, timeout: TimeInterval = idleTimeout) -> Bool {
        now.timeIntervalSince(lastUsedAt) >= timeout
    }

    /// Whether the model should be loaded now: always with "Free memory when
    /// unused" off (Models page), otherwise only when used in the last `timeout`.
    nonisolated static func shouldRun(sleepsWhenUnused: Bool, lastUsedAt: Date, now: Date,
                                      timeout: TimeInterval = idleTimeout) -> Bool {
        !sleepsWhenUnused || !isIdle(lastUsedAt: lastUsedAt, now: now, timeout: timeout)
    }

    private var shouldRun: Bool {
        let models = ModelManager.shared
        return Self.shouldRun(sleepsWhenUnused: models.sleepsWhenUnused, lastUsedAt: lastUsedAt, now: Date(),
                              timeout: models.idleTimeout)
    }

    /// Loaded and ready to answer.
    var isLoaded: Bool { modelReady }

    /// Loaded or loading.
    var isAwake: Bool { model != nil }

    /// Unloaded (or not loaded yet) because nothing used it lately.
    var isAsleep: Bool {
        isNeeded && !isAwake && !shouldRun
    }

    /// The model process, for the System Stats page; nil while asleep.
    var serverPID: Int32? { model?.pid }

    /// The model is about to be needed: keep it loaded, and load it now if
    /// it's asleep so it's ready by the time a rewrite is asked for.
    public func noteUse() {
        lastUsedAt = Date()
        guard isNeeded, !isAwake, !Self.isRunningUnderTests else { return }
        ensureRunning(modelId: ModelManager.shared.activeModelId)
    }

    /// Unloads the model once nothing has used it for `idleTimeout` (unless the
    /// Models page keeps it loaded). The 4 s health timer calls this.
    public func stopIfIdle() {
        guard isAwake, !shouldRun else { return }
        stopOwnedServer()
    }

    /// Loaded and answering this moment (no waiting). Counts as use, so an
    /// asleep model starts loading while something else answers.
    public func isReadyNow() -> Bool {
        noteUse()
        return modelReady
    }

    /// `noteUse`, then waits until the model has loaded (true), or until
    /// nothing is loading or `wakeTimeout` passes (false).
    public func wake() async -> Bool {
        noteUse()
        let deadline = Date().addingTimeInterval(Self.wakeTimeout)
        while Date() < deadline, !Task.isCancelled {
            if modelReady { return true }
            if loadingModelId == nil { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    /// Ends the model process: every byte of the model's memory goes back to macOS.
    /// A rewrite still running fails over to Apple Intelligence.
    public func stopOwnedServer() {
        guard !Self.isRunningUnderTests else { return }
        if let model {
            Self.log.notice("unloading \(self.loadedModelId ?? self.loadingModelId ?? "-", privacy: .public)")
            model.stop()
        }
        loadID &+= 1        // first, so the process's exit reads as expected
        model = nil
        modelReady = false
        loadingModelId = nil
        loadedModelId = nil
        isWarming = false
    }

    private func load(_ modelId: String) {
        guard !Self.isRunningUnderTests else { return }
        // Every load path (launch, wake, model switch, restart) ends here:
        // nothing needs Gemma, so don't load it.
        guard isNeeded, let folder = ModelManager.snapshotFolder(for: modelId) else { return }
        // Loading ~3 GB while macOS is already short of memory pushes the whole Mac
        // into swap: Apple Intelligence answers instead, or the card says why.
        guard !Self.isMemoryTight() else {
            Self.log.notice("not loading \(modelId, privacy: .public): macOS is short of memory")
            return
        }
        stopOwnedServer()       // never two models in memory
        let id = loadID
        let process: ModelProcess
        do {
            process = try ModelProcess(executable: Self.helperURL) { [weak self] status in
                Task { @MainActor in self?.processEnded(id, status: status) }
            }
        } catch {
            Self.log.error("couldn't start the model process: \(String(describing: error), privacy: .public)")
            return
        }
        model = process
        loadingModelId = modelId
        lastUsedAt = Date()     // a fresh load gets a full idle window
        isWarming = true
        Task {
            let started = Date()
            var failure: Error?
            do { try await process.load(folder: folder) } catch { failure = error }
            guard loadID == id else { return }      // stopped or replaced while loading
            if let failure {
                Self.log.error("load of \(modelId, privacy: .public) failed: \(String(describing: failure), privacy: .public)")
                stopOwnedServer()
            } else {
                Self.log.notice("loaded \(modelId, privacy: .public) in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
                loadingModelId = nil
                isWarming = false
                loadedModelId = modelId
                modelReady = true
            }
            await EngineStatus.shared.refresh()
        }
    }

    /// The process ended without being asked to (crash, out of memory). Forget it, so
    /// the next use starts a fresh one; rewrites in flight already failed over to Apple.
    private func processEnded(_ id: Int, status: Int32) {
        guard loadID == id else { return }      // we ended it
        Self.log.error("model process ended unexpectedly (status \(status))")
        CrashReporter.shared.reportModelProcessExit(status: status)
        stopOwnedServer()
        Task { await EngineStatus.shared.refresh() }
    }

    /// macOS's own memory-pressure level (1 normal, 2 warning, 4 critical): warning
    /// or worse means it is already compressing and swapping. Unreadable counts as fine.
    nonisolated static func isMemoryTight(pressureLevel: Int32? = memoryPressureLevel()) -> Bool {
        (pressureLevel ?? 1) >= 2
    }

    nonisolated static func memoryPressureLevel() -> Int32? {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 ? level : nil
    }

    /// The model isn't loaded (asleep, short of memory, or the load failed).
    struct ModelUnavailable: LocalizedError {
        var errorDescription: String? {
            MLXServerController.isMemoryTight()
                ? "Your Mac is short of memory, so the on-device model didn't load · close some apps and try again."
                : "The on-device model isn't loaded · try again in a moment."
        }
    }

    /// Streams one rewrite from the loaded model into `continuation` and finishes it.
    /// Throws `RewriteTruncated` when the answer stops before its end (token budget),
    /// so a cut-off rewrite never replaces the user's text.
    func streamRewrite(systemPrompt: String, userPrompt: String, examples: [(user: String, reply: String)],
                       maxTokens: Int, temperature: Double,
                       continuation: AsyncThrowingStream<String, Error>.Continuation) async throws {
        guard modelReady, let model else { throw ModelUnavailable() }
        noteUse()
        let turns = [ModelRequest.Turn(role: "system", content: systemPrompt)]
            + examples.flatMap { [ModelRequest.Turn(role: "user", content: $0.user), .init(role: "assistant", content: $0.reply)] }
            + [ModelRequest.Turn(role: "user", content: userPrompt)]
        do {
            for try await text in await model.generate(turns: turns, maxTokens: maxTokens, temperature: temperature) {
                continuation.yield(text)
            }
        } catch is ModelProcess.Truncated {
            throw RewriteTruncated()
        }
        try Task.checkCancellation()     // a cancelled answer ends early: never finish it as complete
        continuation.finish()
    }
}
