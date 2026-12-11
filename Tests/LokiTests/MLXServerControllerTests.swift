import Foundation
import Testing
@testable import Loki

/// When the in-process model loads and unloads, and the guards that keep a
/// test run from loading it.
struct MLXServerControllerTests {
    /// Loading ~3 GB while macOS reports memory pressure would push the whole Mac
    /// into swap, so Gemma waits; at normal pressure (or if macOS won't say) it loads.
    @Test func memoryTight_onlyAtWarningOrCriticalPressure() {
        #expect(!MLXServerController.isMemoryTight(pressureLevel: 1))
        #expect(MLXServerController.isMemoryTight(pressureLevel: 2))
        #expect(MLXServerController.isMemoryTight(pressureLevel: 4))
        #expect(!MLXServerController.isMemoryTight(pressureLevel: nil))
    }

    /// Gemma holds ~2.9 GB, so it runs only while something can use it:
    /// Writing, or Voice with AI polish. Voice alone (Apple speech) or polish
    /// left on with Voice off must not keep it loaded.
    @Test func serverNeeded_onlyWhenWritingOrVoicePolishCanUseIt() {
        #expect(MLXServerController.isNeeded(writingEnabled: true, voiceEnabled: false, voicePolish: false))
        #expect(MLXServerController.isNeeded(writingEnabled: false, voiceEnabled: true, voicePolish: true))
        #expect(!MLXServerController.isNeeded(writingEnabled: false, voiceEnabled: true, voicePolish: false))
        #expect(!MLXServerController.isNeeded(writingEnabled: false, voiceEnabled: false, voicePolish: true))
        #expect(!MLXServerController.isNeeded(writingEnabled: false, voiceEnabled: false, voicePolish: false))
    }

    /// The model holds ~1 GB, so it sleeps after 10 minutes unused; anything
    /// sooner would make you wait ~7 s mid-writing. At launch nothing has used
    /// it yet, so it isn't loaded until you type.
    @Test func idle_afterTenMinutesUnused_andAtLaunch() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(!MLXServerController.isIdle(lastUsedAt: t0, now: t0.addingTimeInterval(599)))
        #expect(MLXServerController.isIdle(lastUsedAt: t0, now: t0.addingTimeInterval(600)))
        #expect(MLXServerController.isIdle(lastUsedAt: .distantPast, now: t0), "launch: asleep until first use")
        #expect(MLXServerController.idleTimeout == 600)
    }

    /// "Free memory when unused" off (Models page) is the old behaviour: loaded
    /// from launch, never stopped for being idle, so rewrites never wait.
    @Test func keepLoaded_runsEvenWhenIdle_sleepOnlyWhenIdle() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(MLXServerController.shouldRun(sleepsWhenUnused: false, lastUsedAt: .distantPast, now: t0), "loads at launch")
        #expect(MLXServerController.shouldRun(sleepsWhenUnused: false, lastUsedAt: t0, now: t0.addingTimeInterval(86_400)))
        #expect(MLXServerController.shouldRun(sleepsWhenUnused: true, lastUsedAt: t0, now: t0.addingTimeInterval(599)))
        #expect(!MLXServerController.shouldRun(sleepsWhenUnused: true, lastUsedAt: t0, now: t0.addingTimeInterval(600)))
        #expect(!MLXServerController.shouldRun(sleepsWhenUnused: true, lastUsedAt: .distantPast, now: t0), "asleep at launch")
    }

    /// Every guard that keeps tests away from the real server hangs on this.
    /// Xcode's toolchain runs tests in `swiftpm-testing-helper` from
    /// `LokiTests.xctest`; when that went undetected a test run started a real
    /// 2 GB model and left it loaded.
    @Test func testRunsAreDetectedUnderEveryToolchain() {
        #expect(MLXServerController.isRunningUnderTests)
    }

    /// Typing calls `noteUse` a few times a second. Under tests it must never
    /// load the model or switch the saved model (`ensureRunning` can), or a test
    /// run would change the real app's setup.
    @MainActor @Test func noteUse_underTestsNeverStartsOrSwitchesAnything() {
        let model = ModelManager.shared.activeModelId
        for _ in 0..<5 { MLXServerController.shared.noteUse() }
        #expect(ModelManager.shared.activeModelId == model)
        #expect(!MLXServerController.shared.isAwake)
    }

    /// A rewrite waits for a sleeping model, but when nothing is starting it
    /// (not downloaded, tests) it must answer at once, not after `wakeTimeout`.
    /// Measured against `wakeTimeout` (45 s), the wait this guards against: a busy
    /// test run can delay the answer a few seconds, which is not that bug.
    @MainActor @Test func wake_returnsPromptlyWhenNothingIsStarting() async {
        let started = Date()
        _ = await MLXServerController.shared.wake()
        #expect(Date().timeIntervalSince(started) < MLXServerController.wakeTimeout / 3)
    }

    /// Partial or cancelled HuggingFace snapshots (missing `.safetensors` or
    /// having only `.incomplete` files) must not count as downloaded.
    @Test func isSnapshotComplete_requiresConfigAndSafetensors() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("loki-model-test-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let snapshots = root.appendingPathComponent("snapshots")
        let rev = snapshots.appendingPathComponent("abc123")
        try fm.createDirectory(at: rev, withIntermediateDirectories: true)

        // Empty revision -> false
        #expect(!ModelManager.isSnapshotComplete(at: snapshots))

        // Only config.json (cancelled mid-download) -> false
        try Data("{}".utf8).write(to: rev.appendingPathComponent("config.json"))
        try Data("partial".utf8).write(to: rev.appendingPathComponent("model.safetensors.incomplete"))
        #expect(!ModelManager.isSnapshotComplete(at: snapshots))

        // Complete weights present -> true
        try Data("weights".utf8).write(to: rev.appendingPathComponent("model.safetensors"))
        #expect(ModelManager.isSnapshotComplete(at: snapshots))
    }
}
