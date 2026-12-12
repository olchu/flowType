import AudioToolbox
import CoreAudio
import Foundation

/// Turns the Mac's sound down while recording, so music or a video doesn't
/// play over the user's own voice, and back up after.
///
/// It changes the output device's volume rather than pausing players:
/// macOS no longer tells other apps what is playing, and a Play/Pause key
/// sent while nothing plays would start the music instead.
@MainActor
final class OutputVolumeDucker {
    /// A device turned down, kept in the defaults until it's turned back
    /// up, so a crash or a quit mid-recording doesn't leave the Mac quiet.
    private struct Ducked: Codable {
        /// The device's UID: its `AudioObjectID` changes across restarts.
        let deviceUID: String
        let originalVolume: Float32
        /// The last volume set here; a different one means the user changed
        /// it, and theirs stays.
        var setVolume: Float32
    }

    private static let defaultsKey = "duckedOutputVolume"
    private static let rampStep: Duration = .milliseconds(25)
    /// The user moved the volume if it differs from the one set by more:
    /// more than a step of devices that round it, as Bluetooth headphones
    /// with 16 steps do, which also report a new volume late.
    private static let tolerance: Float32 = 0.07

    private var ducked: Ducked? {
        didSet {
            UserDefaults.standard.set(ducked.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.defaultsKey)
        }
    }
    private var ramp: Task<Void, Never>?

    init() {
        restoreLeftover()
    }

    /// Fades the system output to `fraction` of its volume. Does nothing
    /// when the device has no volume to set, as with HDMI, or is muted.
    func duck(to fraction: Double, over duration: Duration) {
        // Still turned down, or on its way back up from the last recording:
        // the volume from before it is the one to go back to.
        guard let ducked = ducked ?? Self.currentOutput() else { return }
        self.ducked = ducked
        fade(to: Float32(fraction) * ducked.originalVolume, over: duration, thenForgets: false)
    }

    /// Fades back to the volume from before `duck`, unless the user changed
    /// it meanwhile.
    func restore(over duration: Duration) {
        guard let ducked else { return }
        fade(to: ducked.originalVolume, over: duration, thenForgets: true)
    }

    /// Puts the volume back at once, as the app quits: a fade would never
    /// finish.
    func restoreNow() {
        ramp?.cancel()
        guard let ducked else { return }
        self.ducked = nil
        guard let device = Self.device(withUID: ducked.deviceUID),
              Self.volume(of: device, near: ducked.setVolume) != nil
        else {
            return
        }
        Self.setVolume(ducked.originalVolume, of: device)
    }

    /// The default output as it is now, if its volume can be turned down.
    private static func currentOutput() -> Ducked? {
        guard
            let device = CoreAudioDevice.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice),
            let uid = CoreAudioDevice.string(kAudioDevicePropertyDeviceUID, of: device),
            isVolumeSettable(device),
            !isMuted(device),
            let volume = volume(of: device),
            volume > 0
        else {
            return nil
        }
        return Ducked(deviceUID: uid, originalVolume: volume, setVolume: volume)
    }

    private func fade(to target: Float32, over duration: Duration, thenForgets: Bool) {
        ramp?.cancel()
        guard let start = ducked, let device = Self.device(withUID: start.deviceUID) else {
            ducked = nil
            return
        }
        guard let current = Self.volume(of: device, near: start.setVolume) else {
            // The user's volume wins.
            ducked = nil
            return
        }

        let steps = max(1, Int(duration / Self.rampStep))
        ramp = Task { [weak self] in
            for step in 1...steps {
                let volume = current + (target - current) * Float32(step) / Float32(steps)
                guard let self, !Task.isCancelled else { return }
                Self.setVolume(volume, of: device)
                ducked?.setVolume = volume
                if step < steps {
                    try? await Task.sleep(for: Self.rampStep)
                }
            }
            if thenForgets {
                self?.ducked = nil
            }
        }
    }

    /// Left turned down by a crash or a quit during a recording.
    private func restoreLeftover() {
        guard
            let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
            let leftover = try? JSONDecoder().decode(Ducked.self, from: data)
        else {
            return
        }
        defer { ducked = nil }
        guard
            let device = Self.device(withUID: leftover.deviceUID),
            Self.volume(of: device, near: leftover.setVolume) != nil
        else {
            return
        }
        Self.setVolume(leftover.originalVolume, of: device)
    }

    // MARK: Core Audio

    /// The volume of every channel together, as the menu bar sets it.
    private static let volumeAddress = CoreAudioDevice.address(
        kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioDevicePropertyScopeOutput
    )

    private static func device(withUID uid: String) -> AudioObjectID? {
        var address = CoreAudioDevice.address(kAudioHardwarePropertyTranslateUIDToDevice)
        var cfUID = uid as CFString
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &cfUID) { uidPointer in
            AudioObjectGetPropertyData(
                CoreAudioDevice.systemObject, &address,
                UInt32(MemoryLayout<CFString>.size), uidPointer, &size, &device
            )
        }
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    private static func isVolumeSettable(_ device: AudioObjectID) -> Bool {
        var address = volumeAddress
        var isSettable: DarwinBoolean = false
        return AudioObjectHasProperty(device, &address)
            && AudioObjectIsPropertySettable(device, &address, &isSettable) == noErr
            && isSettable.boolValue
    }

    private static func isMuted(_ device: AudioObjectID) -> Bool {
        var address = CoreAudioDevice.address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput)
        var isMuted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectHasProperty(device, &address) else { return false }
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &isMuted) == noErr && isMuted != 0
    }

    private static func volume(of device: AudioObjectID) -> Float32? {
        var address = volumeAddress
        var volume: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &volume) == noErr ? volume : nil
    }

    /// The device's volume, if it is still about `expected`, the last one
    /// set here; nil when the user has changed it.
    private static func volume(of device: AudioObjectID, near expected: Float32) -> Float32? {
        volume(of: device).flatMap { abs($0 - expected) <= tolerance ? $0 : nil }
    }

    private static func setVolume(_ volume: Float32, of device: AudioObjectID) {
        var address = volumeAddress
        var volume = min(max(volume, 0), 1)
        AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &volume)
    }
}
