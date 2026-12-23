import AppKit
import CoreAudio
import StandLockCore

/// Plays once per cue from the coordinator path, never from `showOverlay`, which reruns on screen
/// changes. `NSSound`, not AudioServices: system sound IDs go silent with UI sound effects off.
/// The device is set on every play because outputs come and go between cues.
final class BreakSoundPlayer {
    /// Nil on a system without the sound: the cue stays silent.
    private let approaching = NSSound(named: "Ping")
    /// Softer than the end cue: the start only needs to be noticed, the end must not be missed.
    private let started = NSSound(named: "Tink")
    private let ended = NSSound(named: "Glass")

    func play(_ cue: BreakCue, onBuiltInSpeakers: Bool) {
        let sound: NSSound?
        switch cue {
        case .approaching: sound = approaching
        case .started: sound = started
        case .ended: sound = ended
        }
        guard let sound else { return }
        sound.playbackDeviceIdentifier = onBuiltInSpeakers ? Self.builtInSpeakerUID() : nil
        // An unknown device UID makes play() fail silently; the default output beats no cue.
        if !sound.play(), sound.playbackDeviceIdentifier != nil {
            sound.playbackDeviceIdentifier = nil
            sound.play()
        }
    }

    /// Looked up, not hard-coded: the UID is known only for some Macs, and a wrong one is silence.
    private static func builtInSpeakerUID() -> String? {
        for device in objectIDs(kAudioHardwarePropertyDevices, on: AudioObjectID(kAudioObjectSystemObject)) {
            guard uint32(kAudioDevicePropertyTransportType, on: device) == kAudioDeviceTransportTypeBuiltIn,
                  hasSpeakerStream(device) else { continue }
            var address = propertyAddress(kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal)
            var uid: Unmanaged<CFString>?
            var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr, let uid else { continue }
            return uid.takeRetainedValue() as String
        }
        return nil
    }

    private static func hasSpeakerStream(_ device: AudioObjectID) -> Bool {
        // The M5 Pro speakers report 0x0301, OUTPUT_SPEAKER from IOAudioTypes.h, not 'spkr' (measured 2026-12-23).
        objectIDs(kAudioDevicePropertyStreams, on: device, scope: kAudioObjectPropertyScopeOutput).contains { stream in
            let terminal = uint32(kAudioStreamPropertyTerminalType, on: stream)
            return terminal == kAudioStreamTerminalTypeSpeaker || terminal == 0x0301
        }
    }

    private static func propertyAddress(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    /// Devices on the system object, streams on a device; empty on any error.
    private static func objectIDs(_ selector: AudioObjectPropertySelector, on object: AudioObjectID,
                                  scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var address = propertyAddress(selector, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func uint32(_ selector: AudioObjectPropertySelector, on object: AudioObjectID) -> UInt32? {
        var address = propertyAddress(selector, kAudioObjectPropertyScopeGlobal)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }
}
