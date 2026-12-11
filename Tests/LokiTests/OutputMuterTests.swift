import CoreAudio
import Foundation
import Testing
@testable import Loki

@MainActor
struct OutputMuterTests {
    final class FakeOutput {
        var playing = true
        var muted = false
        var setCalls: [Bool] = []

        var device: OutputMuter.Device {
            OutputMuter.Device(
                defaultOutput: { 42 },
                isPlaying: { _ in self.playing },
                isMuted: { _ in self.muted },
                setMuted: { _, value in self.setCalls.append(value); self.muted = value; return true }
            )
        }
    }

    private func makeDefaults() -> UserDefaults {
        TestDefaults.make("loki.tests.muter.\(UUID().uuidString)")
    }

    /// Music playing through the speakers would be transcribed: mute while
    /// dictating, and give the user their sound back afterwards.
    @Test func mutesPlayingOutput_andRestoresIt() {
        let fake = FakeOutput()
        let muter = OutputMuter(device: fake.device, defaults: makeDefaults())
        muter.mute()
        #expect(fake.muted)
        muter.restore()
        #expect(!fake.muted)
        #expect(fake.setCalls == [true, false])
    }

    /// A user who muted their Mac themselves must stay muted after dictating.
    @Test func neverUnmutesWhatTheUserMuted() {
        let fake = FakeOutput()
        fake.muted = true
        let muter = OutputMuter(device: fake.device, defaults: makeDefaults())
        muter.mute()
        muter.restore()
        #expect(fake.muted)
        #expect(fake.setCalls.isEmpty)
    }

    /// Nothing playing: leave the device alone (no flicker of the menu-bar
    /// volume icon, nothing to restore).
    @Test func leavesSilentOutputAlone() {
        let fake = FakeOutput()
        fake.playing = false
        let muter = OutputMuter(device: fake.device, defaults: makeDefaults())
        muter.mute()
        #expect(fake.setCalls.isEmpty)
    }

    /// A crash mid-dictation must not leave the Mac silently muted forever.
    @Test func nextLaunchUnmutesAfterACrash() {
        let fake = FakeOutput()
        let defaults = makeDefaults()
        OutputMuter(device: fake.device, defaults: defaults).mute()   // "crashes" without restore
        #expect(fake.muted)
        let relaunched = OutputMuter(device: fake.device, defaults: defaults)
        relaunched.restoreAfterCrash()
        #expect(!fake.muted)
        relaunched.restoreAfterCrash()                               // only once
        #expect(fake.setCalls == [true, false])
    }

    /// Escape while listening cancels the dictation and must be consumed, or
    /// the window below also gets it (closes its sheet, Find bar or popover).
    /// Only Escape: every other key keeps reaching the app being dictated into.
    @Test func escapeTap_consumesOnlyEscape() {
        #expect(DictationEscapeTap.consumes(keyCode: 53))
        for other: Int64 in [36, 48, 49, 0, 9, 54, 61] {           // ↩ ⇥ Space A V Right⌘ Right⌥
            #expect(!DictationEscapeTap.consumes(keyCode: other), "key \(other)")
        }
    }
}
