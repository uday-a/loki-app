import CoreAudio
import Foundation
import os

/// Mutes the default output device while dictating so music, videos or calls
/// playing through the speakers aren't picked up by the microphone, then
/// restores it. Only touches a device that is actually playing and wasn't
/// already muted, and only ever unmutes what it muted itself.
///
/// Muting instead of pausing: macOS has no public way to know whether a media
/// player is playing, so a play/pause key could *start* paused music.
@MainActor
final class OutputMuter {
    struct Device {
        var defaultOutput: () -> AudioDeviceID?
        var isPlaying: (AudioDeviceID) -> Bool
        var isMuted: (AudioDeviceID) -> Bool?          // nil: device has no mute control
        var setMuted: (AudioDeviceID, Bool) -> Bool
    }

    static let shared = OutputMuter(device: .coreAudio)

    /// Survives a crash mid-dictation so the next launch can unmute.
    private static let mutedKey = "stt.outputMutedDeviceID"
    private let device: Device
    private let defaults: UserDefaults
    private let log = Logger(subsystem: "com.uday.loki", category: "voice")
    private(set) var mutedDevice: AudioDeviceID?

    init(device: Device, defaults: UserDefaults = .standard) {
        self.device = device
        self.defaults = defaults
    }

    func mute() {
        guard mutedDevice == nil, let id = device.defaultOutput(), device.isPlaying(id),
              device.isMuted(id) == false, device.setMuted(id, true) else { return }
        mutedDevice = id
        defaults.set(Int(id), forKey: Self.mutedKey)
        log.info("muted output while dictating")
    }

    func restore() {
        guard let id = mutedDevice else { return }
        _ = device.setMuted(id, false)
        mutedDevice = nil
        defaults.removeObject(forKey: Self.mutedKey)
        log.info("restored output")
    }

    /// Loki quit or crashed while dictating: unmute what it left muted.
    func restoreAfterCrash() {
        guard let saved = defaults.object(forKey: Self.mutedKey) as? Int else { return }
        defaults.removeObject(forKey: Self.mutedKey)
        let id = AudioDeviceID(saved)
        if device.isMuted(id) == true { _ = device.setMuted(id, false) }
    }
}

extension OutputMuter.Device {
    static var coreAudio: OutputMuter.Device { OutputMuter.Device(
        defaultOutput: {
            var id = AudioDeviceID(0)
            var size = UInt32(MemoryLayout<AudioDeviceID>.size)
            var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                     mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
            return status == noErr && id != kAudioObjectUnknown ? id : nil
        },
        isPlaying: { id in
            // True while any process is sending audio to the device.
            var running = UInt32(0)
            var size = UInt32(MemoryLayout<UInt32>.size)
            var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                                     mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &running) == noErr && running != 0
        },
        isMuted: { id in
            var muted = UInt32(0)
            var size = UInt32(MemoryLayout<UInt32>.size)
            var address = muteAddress
            guard AudioObjectHasProperty(id, &address),
                  AudioObjectGetPropertyData(id, &address, 0, nil, &size, &muted) == noErr else { return nil }
            return muted != 0
        },
        setMuted: { id, muted in
            // ponytail: main-element mute only; devices with per-channel mute only are left alone.
            var value = UInt32(muted ? 1 : 0)
            var address = muteAddress
            var settable = DarwinBoolean(false)
            guard AudioObjectIsPropertySettable(id, &address, &settable) == noErr, settable.boolValue else { return false }
            return AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
        }
    ) }

    private static let muteAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                                                mScope: kAudioDevicePropertyScopeOutput,
                                                                mElement: kAudioObjectPropertyElementMain)
}
