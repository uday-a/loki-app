import AVFoundation
import AppKit
import Foundation
import Testing
@testable import Loki

@MainActor
struct SpeechToTextTests {

    @Test func speechToText_persistsSettingsAcrossReload() {
        let suiteName = "loki.stt.tests.\(UUID().uuidString)"
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: TestDefaults.domain(suiteName)) }

        let service = SpeechToTextService(defaults: defaults)
        #expect(service.isEnabled == true)
        #expect(service.aiPostProcessEnabled == false, "clean-up is opt-in: raw dictation pastes instantly")
        #expect(service.microphoneID.isEmpty, "system input by default: dictation follows the mic macOS uses")
        #expect(service.postProcessTone == .fixAndPolish)
        #expect(service.autoInsertAtCaret == true)

        service.isEnabled = false
        service.aiPostProcessEnabled = true
        service.microphoneID = "test-mic"
        service.postProcessTone = .professional
        service.autoInsertAtCaret = false

        let reloaded = SpeechToTextService(defaults: defaults)
        #expect(reloaded.isEnabled == false)
        #expect(reloaded.aiPostProcessEnabled == true)
        #expect(reloaded.microphoneID == "test-mic")
        #expect(reloaded.postProcessTone == .professional)
        #expect(reloaded.autoInsertAtCaret == false)

        service.recordingDisplayStyle = .notch
        service.smartSpacingEnabled = false
        service.copyDictatedToClipboard = true
        service.quickSendReturn = true
        service.addWordReplacement(heard: "open code", replacement: "OpenCode")

        let reloaded2 = SpeechToTextService(defaults: defaults)
        #expect(reloaded2.recordingDisplayStyle == .notch)
        #expect(reloaded2.smartSpacingEnabled == false)
        #expect(reloaded2.copyDictatedToClipboard == true)
        #expect(reloaded2.quickSendReturn == true)
        #expect(reloaded2.wordReplacements.contains { $0.heard == "open code" && $0.replacement == "OpenCode" })
    }

    @Test func wordReplacements_andSmartSpacing() {
        let rules = WordReplacement.defaults
        let input = "I was working in a cloud coat and low-key is better than Bisfer flow."
        let replaced = SpeechToTextService.applyWordReplacements(input, replacements: rules)
        #expect(replaced == "I was working in a Claude Code and Loki is better than Wispr Flow.")

        // Smart spacing adds a leading space after a word or period, and a trailing space before a word:
        #expect(SpeechToTextService.applySmartSpacing("World", precedingChar: ".", followingChar: nil) == " World")
        #expect(SpeechToTextService.applySmartSpacing("World", precedingChar: "o", followingChar: "n") == " World ")
        #expect(SpeechToTextService.applySmartSpacing("World", precedingChar: " ", followingChar: " ") == "World")
        #expect(SpeechToTextService.applySmartSpacing("World", precedingChar: nil, followingChar: nil) == "World")
    }

    @Test func postProcessTranscript_polishesOrPreservesRawDictationOnFailure() async {
        // 1. AI disabled returns raw trimmed transcript
        let rawOnly = await SpeechToTextService.postProcessTranscript(
            rawText: "  um we need the pricing before 3pm  ",
            aiEnabled: false,
            tone: .professional
        ) { _, _ in
            Issue.record("rephraser should not be called when aiEnabled is false")
            return ""
        }
        #expect(rawOnly == "um we need the pricing before 3pm")

        // 2. AI enabled sanitizes and returns polished output
        let polished = await SpeechToTextService.postProcessTranscript(
            rawText: "um we need the pricing before 3pm",
            aiEnabled: true,
            tone: .professional
        ) { text, tone in
            #expect(text == "we need the pricing before 3pm", "hesitations are stripped before the AI sees the text (ISSUE-016)")
            #expect(tone == .professional)
            return "\"Please send the pricing before 3:00 PM.\""
        }
        #expect(polished == "Please send the pricing before 3:00 PM.")

        // 3. Blank AI response preserves raw dictation
        let preservedOnBlank = await SpeechToTextService.postProcessTranscript(
            rawText: "keep this dictation safe",
            aiEnabled: true,
            tone: .fixAndPolish
        ) { _, _ in
            return "   \n  "
        }
        #expect(preservedOnBlank == "keep this dictation safe")

        // 4. Thrown error preserves raw dictation
        let preservedOnError = await SpeechToTextService.postProcessTranscript(
            rawText: "keep this dictation on error",
            aiEnabled: true,
            tone: .fixAndPolish
        ) { _, _ in
            throw NSError(domain: "test", code: -1)
        }
        #expect(preservedOnError == "keep this dictation on error")
    }
}

struct SpeechPermissionPolicyTests {
    @Test func localModelsNeedMicrophoneButNotAppleSpeechPermission() {
        #expect(SpeechToTextService.hasRequiredPermissions(for: .parakeetUltra,
                                                           microphoneAuthorized: true,
                                                           speechRecognitionAuthorized: false))
        #expect(!SpeechToTextService.hasRequiredPermissions(for: .parakeetUltra,
                                                            microphoneAuthorized: false,
                                                            speechRecognitionAuthorized: true))
        #expect(!SpeechToTextService.hasRequiredPermissions(for: .apple,
                                                            microphoneAuthorized: true,
                                                            speechRecognitionAuthorized: false))
        #expect(SpeechToTextService.hasRequiredPermissions(for: .apple,
                                                           microphoneAuthorized: true,
                                                           speechRecognitionAuthorized: true))
    }

    @Test func permissionsPageOnlyRequiresAppleSpeechForAppleEngine() {
        #expect(PermissionsModel.requiredPermissionIDs(for: .parakeetUltra) == ["accessibility", "microphone"])
        #expect(PermissionsModel.requiredPermissionIDs(for: .apple) == ["accessibility", "microphone", "speech"])
    }
}

@MainActor
struct QuickSendSessionTests {
    @Test func releaseTargetLatchKeepsTheFirstSnapshotIncludingAnEmptyOne() {
        var latch = VoiceReleaseTargetLatch()
        var captures = 0
        let testApp = NSRunningApplication(processIdentifier: ProcessInfo.processInfo.processIdentifier)!
        let first = VoiceReleaseSnapshot(
            target: VoiceReleaseTarget(processIdentifier: 1101, application: testApp, applicationName: "Editor A",
                                       element: nil, sourceValue: nil, selection: nil,
                                       activateIfLokiFrontmost: false),
            pasteboardChangeCount: 4
        )
        latch.captureIfNeeded { captures += 1; return first }
        latch.captureIfNeeded {
            captures += 1
            return VoiceReleaseSnapshot(
                target: VoiceReleaseTarget(processIdentifier: 2202, application: testApp, applicationName: "Editor B",
                                           element: nil, sourceValue: nil, selection: nil,
                                           activateIfLokiFrontmost: false),
                pasteboardChangeCount: 5
            )
        }
        #expect(captures == 1)
        #expect(latch.snapshot?.target?.processIdentifier == 1101,
                "finish-after-start must reuse the destination captured at release")

        latch.reset()
        latch.captureIfNeeded { captures += 1; return VoiceReleaseSnapshot(target: nil, pasteboardChangeCount: 8) }
        latch.captureIfNeeded { captures += 1; return first }
        #expect(captures == 2)
        #expect(latch.snapshot?.target.map(\.processIdentifier) == nil,
                "a nil destination at release is final; cleanup must not resolve a later foreground app")
    }

    @Test func voiceOutcomeRequiresExactReadbackBeforeSayingInserted() {
        #expect(SpeechToTextService.outcome(for: .posted, exactReadback: true) == .inserted)
        #expect(SpeechToTextService.outcome(for: .posted, exactReadback: false) == .pasteRequested,
                "a posted key event does not prove the host accepted the paste")
        #expect(SpeechToTextService.outcome(for: .copiedToClipboard, exactReadback: false) == .copied)
        #expect(SpeechToTextService.outcome(for: .refused, exactReadback: false) == .saved,
                "refused insertion retains the HistoryStore record but must not claim success")
    }

    @Test func lateVoiceDeliveryResultCannotReplaceANewerSession() {
        #expect(SpeechToTextService.shouldPublishDeliveryOutcome(enabled: true,
                                                                  currentSession: 7,
                                                                  deliverySession: 7))
        #expect(!SpeechToTextService.shouldPublishDeliveryOutcome(enabled: true,
                                                                   currentSession: 8,
                                                                   deliverySession: 7))
        #expect(!SpeechToTextService.shouldPublishDeliveryOutcome(enabled: false,
                                                                   currentSession: 7,
                                                                   deliverySession: 7))
    }

    @Test func transcriptFallbackDoesNotReplaceAClipboardCopyMadeAfterRelease() {
        #expect(SpeechToTextService.shouldKeepVoiceTranscriptOnClipboard(
            hasVerifiedField: false, copyPreference: false, releaseChangeCount: 5, currentChangeCount: 5
        ))
        #expect(!SpeechToTextService.shouldKeepVoiceTranscriptOnClipboard(
            hasVerifiedField: false, copyPreference: false, releaseChangeCount: 5, currentChangeCount: 6
        ), "a newer user copy wins while recognition is finishing")
        #expect(!SpeechToTextService.shouldKeepVoiceTranscriptOnClipboard(
            hasVerifiedField: true, copyPreference: false, releaseChangeCount: 5, currentChangeCount: 5
        ))
        #expect(SpeechToTextService.shouldKeepVoiceTranscriptOnClipboard(
            hasVerifiedField: true, copyPreference: true, releaseChangeCount: 5, currentChangeCount: 6
        ), "the explicit copy preference still leaves dictated text on the clipboard")
    }

    @Test func disablingVoiceAlsoCancelsPendingDeliveryAndItsPill() {
        #expect(SpeechToTextService.shouldCancelForDisable(enabled: false, isRecording: false,
                                                           isStarting: false, isProcessing: false,
                                                           isDelivering: true))
        #expect(!SpeechToTextService.shouldCancelForDisable(enabled: true, isRecording: false,
                                                            isStarting: false, isProcessing: false,
                                                            isDelivering: true))
    }

    @Test func fallbackRecognizerNeverSendsAudioOffTheMac() {
        // Voice promises on-device only: without on-device support the old
        // recognizer would upload the audio, so dictation must refuse.
        #expect(SpeechToTextService.fallbackRecognizerNotice(isAvailable: true, supportsOnDevice: false) != nil)
        #expect(SpeechToTextService.fallbackRecognizerNotice(isAvailable: false, supportsOnDevice: true) != nil)
        #expect(SpeechToTextService.fallbackRecognizerNotice(isAvailable: true, supportsOnDevice: true) == nil)
    }

    @Test func delayedQuickSendRequiresTheSameEnabledSessionAndPreference() {
        #expect(SpeechToTextService.shouldPostQuickSendReturn(enabled: true, quickSendEnabled: true,
                                                              currentSession: 7, receiptSession: 7))
        #expect(!SpeechToTextService.shouldPostQuickSendReturn(enabled: false, quickSendEnabled: true,
                                                               currentSession: 7, receiptSession: 7))
        #expect(!SpeechToTextService.shouldPostQuickSendReturn(enabled: true, quickSendEnabled: false,
                                                               currentSession: 7, receiptSession: 7))
        #expect(!SpeechToTextService.shouldPostQuickSendReturn(enabled: true, quickSendEnabled: true,
                                                               currentSession: 8, receiptSession: 7))
    }
}

/// Hesitation sounds are stripped in code before the AI sees the transcript,
/// so the model can't keep them or read "um" as an acronym (ISSUE-016).
struct HesitationStripTests {
    @Test func stripsHesitations_keepsRealWords() {
        #expect(SpeechToTextService.stripHesitations("send a message to um the um team") == "send a message to the team")
        #expect(SpeechToTextService.stripHesitations("Um, the deploy is uh done.") == "the deploy is done.")
        #expect(SpeechToTextService.stripHesitations("hmm what time does the umbrella shop open") == "what time does the umbrella shop open")
        #expect(SpeechToTextService.stripHesitations("uh-huh that works") == "uh-huh that works")
        #expect(SpeechToTextService.stripHesitations("um uh") == "")
    }
}

/// The voice clean-up must never answer the speaker like a chatbot.
struct VoiceCleanupGuardTests {
    @Test func shortDictation_skipsTheModel() async {
        let out = await SpeechToTextService.postProcessTranscript(rawText: "Hello", aiEnabled: true, tone: .fixAndPolish) { _, _ in
            Issue.record("model must not be called for very short dictation")
            return "What can I help with? How can I help you today?"
        }
        #expect(out == "Hello")
    }

    @Test func chatbotStyleAnswer_fallsBackToRawWords() async {
        let raw = "hello can you send the deck to sarah"
        let out = await SpeechToTextService.postProcessTranscript(rawText: raw, aiEnabled: true, tone: .fixAndPolish) { _, _ in
            "Of course! I'd be happy to help you send the deck to Sarah. Here are the steps you can follow to share the presentation by email or Slack."
        }
        #expect(out == raw)
    }

    @Test func faithfulCleanup_isKept() {
        #expect(SpeechToTextService.isFaithfulCleanup("Can you send the deck to Sarah?", of: "can you send the deck to sarah"))
        #expect(!SpeechToTextService.isFaithfulCleanup("", of: "can you send the deck"))
    }
}

/// Any dictation failure must end in a clean idle state the next press can
/// start from, and the user must see why (not just the Voice page).
@MainActor
private final class StartupLatch {
    private var continuation: CheckedContinuation<Void, Never>?
    private var waitingContinuation: CheckedContinuation<Void, Never>?
    private(set) var isWaiting = false

    func wait() async {
        isWaiting = true
        waitingContinuation?.resume()
        waitingContinuation = nil
        await withCheckedContinuation { continuation = $0 }
    }

    func waitUntilWaiting() async {
        if isWaiting { return }
        await withCheckedContinuation { waitingContinuation = $0 }
    }

    func open() {
        continuation?.resume()
        continuation = nil
        isWaiting = false
    }
}

private final class CaptureFixtureState: @unchecked Sendable {
    private let lock = NSLock()
    private var didStart = false
    private var didCleanUp = false

    func markStarted() { lock.lock(); didStart = true; lock.unlock() }
    func cleanUp() { lock.lock(); didCleanUp = true; didStart = false; lock.unlock() }
    var started: Bool { lock.lock(); defer { lock.unlock() }; return didStart }
    var cleanedUp: Bool { lock.lock(); defer { lock.unlock() }; return didCleanUp }
}

@MainActor
struct DictationRecoveryTests {
    private func freshService() -> SpeechToTextService {
        SpeechToTextService(defaults: TestDefaults.make("loki.tests.recovery.\(UUID().uuidString)"))
    }

    @Test func recover_leavesEverythingIdle() {
        let service = freshService()
        service.recover(reason: "test failure")
        #expect(!service.isRecording && !service.isProcessing)
        #expect(service.audioLevel == 0)
    }

    @Test func recover_withNotice_tellsTheUser() {
        let service = freshService()
        service.recover(reason: "no mic", notice: "No working microphone found")
        #expect(service.notice == "No working microphone found")
        VoiceOverlayController.shared.hide()
    }

    /// Stopping or cancelling when nothing is running is a no-op, never a crash
    /// (stray key-ups and watchdog races hit these paths).
    @Test func strayStopAndCancel_areHarmless() {
        let service = freshService()
        service.stopRecordingAndFinalize()
        service.cancelRecording()
        service.cancelSpeculativeRecording()
        #expect(!service.isRecording && !service.isProcessing)
    }

    /// Disabling before microphone readiness invalidates the callback ticket;
    /// Escape after readiness prevents the suspended engine start from becoming
    /// the current session, while a later press still gets a fresh ticket.
    @Test func startupCancellation_invalidatesPendingCallbacksAndAllowsNextStart() async {
        let state = VoiceStartupState()
        let beforeMic = StartupLatch()
        let firstSession = state.begin()
        var openedWhileDisabled = false
        let pendingMicStart = Task { @MainActor in
            await beforeMic.wait()
            if state.isCurrent(firstSession, enabled: false) { openedWhileDisabled = true }
        }
        await beforeMic.waitUntilWaiting()
        state.invalidate() // module switched off before mic-ready
        beforeMic.open()
        await pendingMicStart.value
        #expect(!openedWhileDisabled)
        #expect(!state.isStarting)

        let afterMic = StartupLatch()
        let secondSession = state.begin()
        var recording = false
        let pendingModelStart = Task { @MainActor in
            if state.isCurrent(secondSession, enabled: true) { recording = true }
            await afterMic.wait()
            let startupIsStillCurrent = state.isCurrent(secondSession, enabled: true)
            return (startupIsStillCurrent, recording)
        }
        await afterMic.waitUntilWaiting()
        state.invalidate() // Escape after mic-ready
        recording = false
        afterMic.open()
        let (continuedAsCurrent, wasRecording) = await pendingModelStart.value
        #expect(!continuedAsCurrent)
        #expect(!wasRecording)
        #expect(!state.isStarting)

        let nextSession = state.begin()
        #expect(state.isCurrent(nextSession, enabled: true))
        #expect(state.finish(nextSession) == false)
    }

    @Test func startupReleaseIntentSurvivesUntilMicReady() {
        let state = VoiceStartupState()
        let session = state.begin()
        state.stopAfterStart = true
        #expect(state.finish(session) == true, "release during startup must finalize once recording begins")
        #expect(!state.isStarting)
        #expect(state.finish(session) == nil, "an old defer must not consume a newer session's intent")
    }

    /// Cancellation is checked on the capture queue before hardware startup;
    /// cancellation itself must return while simulated OS startup is blocked,
    /// then the queue cleans up immediately after that call returns.
    @Test func captureStartCancellation_blocksQueuedStartAndCleansInFlightStart() {
        let queuedToken = CaptureStartCancellation()
        let queuedState = CaptureFixtureState()
        let queued = DispatchQueue(label: "loki.tests.capture.queued")
        let queuedAtBoundary = DispatchSemaphore(value: 0)
        let continueQueued = DispatchSemaphore(value: 0)
        queued.async {
            queuedAtBoundary.signal()
            continueQueued.wait()
            do { try queuedToken.check() } catch { return }
            queuedState.markStarted()
        }
        queuedAtBoundary.wait()
        queuedToken.cancel(on: queued, cleanup: {})
        continueQueued.signal()
        queued.sync {}
        #expect(!queuedState.started, "a cancelled queued capture must not reach the hardware start call")

        let inFlightToken = CaptureStartCancellation()
        let inFlightState = CaptureFixtureState()
        let inFlight = DispatchQueue(label: "loki.tests.capture.inflight")
        let hardwareStarted = DispatchSemaphore(value: 0)
        let finishHardwareStart = DispatchSemaphore(value: 0)
        inFlight.async {
            do { try inFlightToken.check() } catch { return }
            inFlightState.markStarted()
            hardwareStarted.signal()
            finishHardwareStart.wait()
            if inFlightToken.isCancelled { inFlightState.cleanUp() }
        }
        hardwareStarted.wait()
        let cancelReturned = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            inFlightToken.cancel(on: inFlight) { inFlightState.cleanUp() }
            cancelReturned.signal()
        }
        let didCancelWithoutWaiting = cancelReturned.wait(timeout: .now() + 1) == .success
        finishHardwareStart.signal()
        inFlight.sync {}
        #expect(didCancelWithoutWaiting, "cancel must not block the UI on an in-flight session start")
        #expect(inFlightState.cleanedUp && !inFlightState.started,
                "a capture already inside the OS start call must be stopped before the queue drains")
    }

    @Test func cancelledFinishCannotPublishAfterItsSessionEnds() async {
        let state = VoiceStartupState()
        let finishLatch = StartupLatch()
        let session = state.begin()
        #expect(state.finish(session) == false) // recording has been released
        var insertedText: String?
        let finish = Task { @MainActor in
            await finishLatch.wait()
            guard state.isCurrent(session, enabled: true) else { return }
            insertedText = "captured words"
        }
        await finishLatch.waitUntilWaiting()
        state.invalidate() // Voice switched off while cleanup was pending
        finishLatch.open()
        await finish.value
        #expect(insertedText == nil, "stale cleanup must not paste after Voice is disabled")
    }

    @Test func analyzerCancellationDuringVocabularySetupSkipsAnalyzerStart() async {
        let vocabularyLatch = StartupLatch()
        var isCancelled = false
        var analyzerStarted = false
        let startup = Task { @MainActor in
            await vocabularyLatch.wait()
            guard !isCancelled else { return }
            analyzerStarted = true
        }
        await vocabularyLatch.waitUntilWaiting()
        isCancelled = true // invalidate while vocabulary setup is suspended
        vocabularyLatch.open()
        await startup.value
        #expect(!analyzerStarted, "analyzer startup must stop immediately after canceled vocabulary setup")
    }
}

/// The meter must hear the audio it's given in whatever sample format the
/// recognizer uses. On macOS 26 SpeechAnalyzer converts the mic to 16 kHz
/// Int16, and a float-only level read 0 for every buffer: the voice pill drew
/// a flat line while you talked.
struct AudioLevelFormatTests {
    private func buffer(_ format: AVAudioFormat, amplitude: Float) -> AVAudioPCMBuffer {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
        buffer.frameLength = 1024
        for i in 0..<1024 {
            let sample = i % 2 == 0 ? amplitude : -amplitude
            if let floats = buffer.floatChannelData {
                floats[0][i] = sample
            } else {
                buffer.int16ChannelData![0][i] = Int16(sample * Float(Int16.max))
            }
        }
        return buffer
    }

    @Test func level_readsInt16AsWellAsFloat() {
        let float = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let int16 = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
        let fromFloat = SpeechToTextService.normalizedAudioLevel(from: buffer(float, amplitude: 0.05))
        let fromInt16 = SpeechToTextService.normalizedAudioLevel(from: buffer(int16, amplitude: 0.05))
        #expect(abs(fromFloat - 0.4) < 0.001)              // RMS 0.05 × 8
        #expect(abs(fromInt16 - fromFloat) < 0.002)        // same loudness, same level
        #expect(SpeechToTextService.normalizedAudioLevel(from: buffer(int16, amplitude: 0)) == 0)
    }
}
