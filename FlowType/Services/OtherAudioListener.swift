import Accelerate
import AudioToolbox
import CoreAudio
import Foundation

/// Listens to what the other apps play, to tell whether any of them makes a
/// sound. Only the loudest sample is kept; nothing is recorded.
///
/// Whether an app plays can't be told otherwise: macOS no longer tells
/// other apps what is playing, and an app can keep its output running in
/// silence, as background helpers do. Listening needs the System Audio
/// Recording permission; without it the tap hears only silence.
nonisolated enum OtherAudioListener {
    /// Quieter than this, there's nothing to turn down: about -60 dBFS,
    /// far below a quiet passage of music. Silent outputs send zeros.
    private static let audiblePeak: Float = 0.001

    static var isSupported: Bool {
        if #available(macOS 14.2, *) { true } else { false }
    }

    /// `.unknown` when TCC can't be asked, as a macOS update may change
    /// its private functions.
    static var permission: PermissionStatus {
        guard let preflight = TCC.preflight else { return .unknown }
        switch preflight(TCC.service, nil) {
        case 0: return .granted
        case 1: return .denied
        default: return .notDetermined
        }
    }

    /// Shows the system's request once; afterwards only System Settings can
    /// change the answer.
    static func requestPermission() async {
        guard let request = TCC.request else { return }
        let answer = Once()
        await withCheckedContinuation { continuation in
            // A private function: resumed only on its first answer.
            request(TCC.service, nil) { _ in
                if answer.isFirst() { continuation.resume() }
            }
        }
    }

    /// Whether our own listening device is the one with `uid`: it comes and
    /// goes with every dictation and is no microphone.
    static func isOwnDevice(uid: String) -> Bool {
        uid.hasPrefix(aggregateUIDPrefix)
    }

    private static let aggregateUIDPrefix = "FlowType.listening."

    /// Listens until the other apps make a sound: true as soon as they do,
    /// so a pause between two tracks or in a call doesn't count; false when
    /// cancelled first, or when the output isn't running at all, which isn't
    /// woken up just to hear it's silent. Nil when it can't tell: before
    /// macOS 14.2, or without the permission, as a tap that isn't allowed
    /// hears only silence. Listening before the permission was asked for
    /// would ask in the middle of a dictation.
    static func waitForSound() async -> Bool? {
        guard #available(macOS 14.2, *), permission != .notDetermined, permission != .denied else { return nil }
        let listening = Task.detached(priority: .userInitiated) {
            guard isOutputRunning() else { return false }
            return await listenUntilSound()
        }
        return await withTaskCancellationHandler {
            await listening.value
        } onCancel: {
            listening.cancel()
        }
    }

    private static func isOutputRunning() -> Bool {
        guard let output = CoreAudioDevice.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) else { return false }
        var address = CoreAudioDevice.address(kAudioDevicePropertyDeviceIsRunningSomewhere)
        var isRunning: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(output, &address, 0, nil, &size, &isRunning) == noErr && isRunning != 0
    }

    /// Whether the other apps played an audible sample before the task was
    /// cancelled; false when the tap couldn't be set up.
    @available(macOS 14.2, *)
    private static func listenUntilSound() async -> Bool {
        // Flow Type's own cues aren't the other apps' sound.
        let ownProcess = CoreAudioDevice.object(kAudioHardwarePropertyTranslatePIDToProcessObject, for: getpid())
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: ownProcess.map { [$0] } ?? [])
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var tap = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateProcessTap(description, &tap) == noErr else { return false }
        defer { AudioHardwareDestroyProcessTap(tap) }

        guard
            let output = CoreAudioDevice.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice),
            let outputUID = CoreAudioDevice.string(kAudioDevicePropertyDeviceUID, of: output)
        else {
            return false
        }
        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Flow Type listening",
            kAudioAggregateDeviceUIDKey: aggregateUIDPrefix + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: description.uuid.uuidString],
            ],
        ]
        var aggregate = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateAggregateDevice(aggregateDescription as CFDictionary, &aggregate) == noErr else { return false }
        defer { AudioHardwareDestroyAggregateDevice(aggregate) }

        let meter = PeakMeter()
        var procID: AudioDeviceIOProcID?
        let queue = DispatchQueue(label: "Flow Type listening", qos: .userInitiated)
        let created = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregate, queue) { _, input, _, _, _ in
            for buffer in UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)) {
                guard let samples = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                var peak: Float = 0
                vDSP_maxmgv(samples, 1, &peak, vDSP_Length(Int(buffer.mDataByteSize) / MemoryLayout<Float>.size))
                meter.record(peak)
            }
        }
        guard created == noErr, let procID else { return false }
        defer { AudioDeviceDestroyIOProcID(aggregate, procID) }
        guard AudioDeviceStart(aggregate, procID) == noErr else { return false }
        while meter.peak <= audiblePeak, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(10))
        }
        AudioDeviceStop(aggregate, procID)
        return meter.peak > audiblePeak
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var hasHappened = false

        func isFirst() -> Bool {
            lock.withLock {
                defer { hasHappened = true }
                return !hasHappened
            }
        }
    }

    /// The loudest sample so far, written from the audio thread.
    private final class PeakMeter: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Float = 0

        var peak: Float {
            lock.withLock { value }
        }

        func record(_ peak: Float) {
            lock.withLock { value = max(value, peak) }
        }
    }

    /// The System Audio Recording permission has no public API to check or
    /// ask for; TCC's own functions do both, as the system's apps use them.
    private enum TCC {
        typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int32
        typealias Request = @convention(c) (CFString, CFDictionary?, @escaping (Bool) -> Void) -> Void

        static let service = "kTCCServiceAudioCapture" as CFString
        private static let library = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)
        static let preflight = library.flatMap { dlsym($0, "TCCAccessPreflight") }.map { unsafeBitCast($0, to: Preflight.self) }
        static let request = library.flatMap { dlsym($0, "TCCAccessRequest") }.map { unsafeBitCast($0, to: Request.self) }
    }
}
