import CoreAudio
import Foundation

/// The Core Audio reads the microphone list and the volume ducking share.
nonisolated enum CoreAudioDevice {
    static let systemObject = AudioObjectID(kAudioObjectSystemObject)

    static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    /// The system's default device of a kind, such as
    /// `kAudioHardwarePropertyDefaultInputDevice`, if there is one.
    static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var address = address(selector)
        var id = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard
            AudioObjectGetPropertyData(systemObject, &address, 0, nil, &size, &id) == noErr,
            id != kAudioObjectUnknown
        else {
            return nil
        }
        return id
    }

    /// The object a translation such as `kAudioHardwarePropertyTranslateUIDToDevice`
    /// gives for `qualifier`, if there is one.
    static func object<Qualifier>(_ selector: AudioObjectPropertySelector, for qualifier: Qualifier) -> AudioObjectID? {
        var address = address(selector)
        var qualifier = qualifier
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &qualifier) {
            AudioObjectGetPropertyData(systemObject, &address, UInt32(MemoryLayout<Qualifier>.size), $0, &size, &object)
        }
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    static func string(_ selector: AudioObjectPropertySelector, of id: AudioDeviceID) -> String? {
        var address = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else {
            return nil
        }
        return value?.takeRetainedValue() as String?
    }
}
