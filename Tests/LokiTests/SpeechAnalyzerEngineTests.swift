import AVFoundation
import CoreAudio
import Testing
@testable import Loki

/// SpeechAnalyzer path (macOS 26+): the mic's native format must be converted
/// to the analyzer's format, or the transcriber receives nothing usable.
struct SpeechAnalyzerEngineTests {
    /// Streaming 1 s of 44.1 kHz stereo mic audio yields ~1 s at the analyzer's
    /// 16 kHz mono (the resampler holds back a few ms to prime itself).
    @Test func bufferConverter_resamplesMicAudioToAnalyzerFormat() throws {
        let mic = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        let analyzer = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true))
        let converter = BufferConverter(from: mic, to: analyzer)
        var total = 0
        for _ in 0..<10 {                                // 10 × 100 ms
            let input = try #require(AVAudioPCMBuffer(pcmFormat: mic, frameCapacity: 4_410))
            input.frameLength = 4_410
            for ch in 0..<2 { for i in 0..<4_410 { input.floatChannelData![ch][i] = sin(Float(i) * 0.05) * 0.5 } }
            let output = try #require(converter.convert(input))
            #expect(output.format == analyzer)
            total += Int(output.frameLength)
        }
        #expect(abs(total - 16_000) <= 320, "1 s at 16 kHz ≈ 16000 frames, got \(total)")
    }

    @Test func bufferConverter_passesThroughMatchingFormat() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let input = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 160))
        input.frameLength = 160
        #expect(BufferConverter(from: format, to: format).convert(input) === input)
    }

    /// On macOS 26+ English must route to SpeechAnalyzer, not the fallback.
    @MainActor @Test func english_isSupportedBySpeechAnalyzer() async {
        guard #available(macOS 26.0, *) else { return }
        let locale = await SpeechAnalyzerEngine.supportedLocale(for: "en")
        #expect(locale?.language.languageCode?.identifier == "en")
    }
}

/// Capture is bound to one mic in a fixed fallback order, and asks the
/// device for the analyzer's format so no conversion is needed.
struct MicrophoneCaptureTests {
    @Test func settings_requestTheAnalyzerFormat() throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true))
        let settings = MicrophoneCapture.settings(for: format)
        #expect(settings[AVSampleRateKey] as? Double == 16_000)
        #expect(settings[AVNumberOfChannelsKey] as? AVAudioChannelCount == 1)
        #expect(settings[AVLinearPCMBitDepthKey] as? UInt32 == 16)
        #expect(settings[AVLinearPCMIsFloatKey] as? Bool == false)
        #expect(settings[AVLinearPCMIsNonInterleaved] as? Bool == false)
    }

    /// A chosen mic is tried first, so dictation records from the device the
    /// user picked; with no choice the system input leads. No device twice.
    @Test func candidates_chosenFirstAndUnique() {
        let systemFirst = MicrophoneCapture.candidates(preferredID: "")
        #expect(systemFirst.first?.uniqueID == AVCaptureDevice.default(for: .audio)?.uniqueID)
        if let last = systemFirst.last {
            let chosen = MicrophoneCapture.candidates(preferredID: last.uniqueID)
            #expect(chosen.first?.uniqueID == last.uniqueID)
            #expect(Set(chosen.map(\.uniqueID)).count == chosen.count)
        }
    }
}
