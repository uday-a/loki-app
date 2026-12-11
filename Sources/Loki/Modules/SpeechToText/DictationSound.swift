import AppKit
import Foundation

/// The cue played when dictation starts and ends.
public enum DictationSound: String, CaseIterable, Identifiable, Sendable {
    case chime, glass, tink, pop, off

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .chime: return "Soft chime"
        case .glass: return "Glass"
        case .tink: return "Tink"
        case .pop: return "Pop"
        case .off: return "Off"
        }
    }

    /// How long the start cue rings; output is muted only after it.
    var startDuration: TimeInterval {
        switch self {
        case .chime: return 0.1
        case .off: return 0
        default: return 0.15
        }
    }

    @MainActor func play(start: Bool) {
        Self.sound(for: self, start: start)?.play()
    }

    @MainActor private static var cache: [String: NSSound] = [:]

    @MainActor private static func sound(for kind: DictationSound, start: Bool) -> NSSound? {
        let key = "\(kind.rawValue).\(start)"
        if let cached = cache[key] {
            cached.stop()                       // replay from the top if pressed again quickly
            return cached
        }
        let sound: NSSound?
        switch kind {
        case .chime:
            // One short bell tick: higher to start (E6), lower to end (B5).
            sound = NSSound(data: chimeWAV(notes: [(start ? 1318.5 : 987.8, 0)]))
        case .glass: sound = NSSound(named: "Glass")
        case .tink: sound = NSSound(named: "Tink")
        case .pop: sound = NSSound(named: "Pop")
        case .off: return nil
        }
        sound?.volume = kind == .chime ? 1 : 0.35
        cache[key] = sound
        return sound
    }

    /// Soft bell tones: sine plus a quiet octave overtone, 3 ms attack and a
    /// fast exponential fade, as a 16-bit mono WAV.
    nonisolated static func chimeWAV(notes: [(frequency: Double, start: Double)], duration: Double = 0.12,
                                     peak: Double = 0.14, sampleRate: Double = 44_100) -> Data {
        let count = Int(duration * sampleRate)
        var samples = [Int16](repeating: 0, count: count)
        for i in 0..<count {
            let t = Double(i) / sampleRate
            var value = 0.0
            for note in notes where t >= note.start {
                let local = t - note.start
                let envelope = min(1, local / 0.003) * exp(-local / 0.035)
                let phase = 2 * Double.pi * note.frequency * local
                value += envelope * (sin(phase) + 0.1 * sin(2 * phase))
            }
            samples[i] = Int16(max(-1, min(1, value * peak)) * Double(Int16.max))
        }
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let byteCount = UInt32(count * 2)
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36) + byteCount)
        data.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(sampleRate)); append(UInt32(sampleRate * 2)); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(byteCount)
        samples.forEach { append($0) }
        return data
    }
}
