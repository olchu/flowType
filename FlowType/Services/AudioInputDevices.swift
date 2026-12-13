import CoreAudio
import Foundation

/// A device that can record. `uid` stays the same when it is unplugged and
/// after a restart, unlike `id`, so settings keep the `uid`.
struct AudioInputDevice: Identifiable, Equatable {
    let id: AudioDeviceID
    let uid: String
    let name: String
}

enum AudioInputDevices {
    private static let systemObject = CoreAudioDevice.systemObject
    private static var devicesAddress = CoreAudioDevice.address(kAudioHardwarePropertyDevices)

    /// Every connected device with input channels, by name.
    static func all() -> [AudioInputDevice] {
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(systemObject, &devicesAddress, 0, nil, &size) == noErr else {
            return []
        }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(systemObject, &devicesAddress, 0, nil, &size, &ids) == noErr else {
            return []
        }

        return ids
            .filter(hasInput)
            .compactMap { id in
                guard
                    let uid = CoreAudioDevice.string(kAudioDevicePropertyDeviceUID, of: id),
                    !OtherAudioListener.isOwnDevice(uid: uid),
                    let name = CoreAudioDevice.string(kAudioObjectPropertyName, of: id)
                else {
                    return nil
                }
                return AudioInputDevice(id: id, uid: uid, name: name)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The system's microphone, if there is one.
    nonisolated static func defaultInputID() -> AudioDeviceID? {
        CoreAudioDevice.defaultDevice(kAudioHardwarePropertyDefaultInputDevice)
    }

    /// Calls `handler` on the main thread whenever a device is connected or
    /// disconnected, for as long as the app runs.
    static func onChange(_ handler: @escaping @MainActor () -> Void) {
        AudioObjectAddPropertyListenerBlock(systemObject, &devicesAddress, .main) { _, _ in
            MainActor.assumeIsolated(handler)
        }
    }

    private static func hasInput(_ id: AudioDeviceID) -> Bool {
        var address = CoreAudioDevice.address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr && size > 0
    }
}
