import Foundation
import Testing
@testable import Loki

/// The pill's trace is read as the shape of what you just said, so it must
/// keep loud moments (peaks inside a bar aren't averaged away), scroll at a
/// steady pace whatever the audio buffer rate, and never draw past full.
struct VoiceTraceTests {

    @Test func trace_keepsThePeakWithinEachBar() {
        var trace = LevelTrace()
        trace.record(0.2, at: 0)
        trace.record(0.9, at: 0.03)      // same 80 ms bar: the loud syllable wins
        trace.record(0.1, at: 0.06)
        #expect(trace.bars.last == LevelTrace.loudness(0.9))
        #expect(trace.bars.count == LevelTrace.capacity)
    }

    @Test func trace_scrollsOneBarPerBucketNewestLast() {
        var trace = LevelTrace()
        trace.record(0.3, at: 0)
        trace.record(0.6, at: 0.08)
        trace.record(0.4, at: 0.16)
        #expect(Array(trace.bars.suffix(3)) == [0.3, 0.6, 0.4].map(LevelTrace.loudness))
        #expect(trace.bars.count == LevelTrace.capacity)    // fixed width: the oldest bar drops off
    }

    @Test func trace_clampsLevels() {
        var trace = LevelTrace()
        trace.record(3, at: 0)
        trace.record(-1, at: 1)
        #expect(Array(trace.bars.suffix(2)) == [1, 0])
    }

    /// Meters must read loudness, not linear RMS: ordinary speech into a
    /// laptop mic is about −40…−30 dBFS, which the service reports as
    /// 0.08…0.24, and drew as a flat dotted line. Speech must reach a visible
    /// height; room noise and silence must stay flat.
    @Test func trace_speechDrawsVisibleBarsAndSilenceStaysFlat() {
        var trace = LevelTrace()
        trace.record(0.08, at: 0)        // quiet speech, about −40 dBFS
        trace.record(0.24, at: 0.08)     // normal speech, about −30 dBFS
        trace.record(0.002, at: 0.16)    // room noise, about −72 dBFS
        let bars = Array(trace.bars.suffix(3))
        #expect(bars[0] >= 0.3)
        #expect(bars[1] >= 0.6)
        #expect(bars[2] == 0)
        #expect(LevelTrace.loudness(1) == 1)
        #expect(LevelTrace.loudness(0) == 0)
    }

    /// m:ss, rounded down, so the timer never shows a second you haven't spoken.
    @Test func elapsed_formatsMinutesAndSeconds() {
        #expect(LevelTrace.elapsed(0) == "0:00")
        #expect(LevelTrace.elapsed(7.9) == "0:07")
        #expect(LevelTrace.elapsed(65) == "1:05")
        #expect(LevelTrace.elapsed(-3) == "0:00")
    }
}
