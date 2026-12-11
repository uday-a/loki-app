import Foundation
import Testing
@testable import Loki

struct DictationSoundTests {
    /// The chime is generated in code, so a broken header would mean silence
    /// at every dictation; and it must stay soft (well under full scale) and
    /// fade out, so it never startles or bleeds into the recording.
    @Test func chimeWAV_isAValidSoftFadingTone() {
        let data = DictationSound.chimeWAV(notes: [(1318.5, 0)])
        #expect(String(decoding: data.prefix(4), as: UTF8.self) == "RIFF")
        #expect(String(decoding: data[8..<16], as: UTF8.self) == "WAVEfmt ")
        let samples = data.dropFirst(44).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        #expect(samples.count == Int(0.12 * 44_100))     // a tick, not a jingle
        let peak = samples.map { abs(Int($0)) }.max() ?? 0
        #expect(peak > 1000 && peak < Int(Double(Int16.max) * 0.2))
        let tail = samples.suffix(200).map { abs(Int($0)) }.max() ?? 0
        #expect(tail < peak / 10)
    }
}
