import Accelerate
import AudioToolbox
import CoreAudio
import Foundation

/// Records from one input device through Core Audio's HAL unit.
///
/// AVAudioEngine's input node always opens the system's default input first
/// and moves to another device only after that. When the default is a
/// Bluetooth headset such as AirPods, opening it switches the headset to its
/// call profile, and AVFAudio waits up to three seconds for the switch even
/// when the recording then comes from the built-in microphone. This unit
/// opens only the device it is given.
///
/// Opening and stopping talk to the device and may hang; see AudioInputStall.
nonisolated final class AudioInputCapture: @unchecked Sendable {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    private static let noDevice = Failure(errorDescription: "No microphone input device is available.")
    private static let cannotOpen = Failure(errorDescription: "Could not open the microphone.")

    /// The rate of the samples handed out, the device's own.
    let sampleRate: Double

    private let unit: AudioUnit
    /// Frames each channel's buffer holds.
    private let capacity: Int
    private let channels: [UnsafeMutablePointer<Float>]
    private let buffers: UnsafeMutableAudioBufferListPointer
    /// Samples are handed out at least this many at a time.
    private let chunkSize: Int
    /// Mono samples gathered on the real-time thread until there are
    /// `chunkSize`; preallocated, since that thread mustn't allocate often.
    private let pending: UnsafeMutablePointer<Float>
    private var pendingCount = 0
    /// Samples are handed out here rather than on Core Audio's real-time
    /// thread, which mustn't wait on anything.
    private let queue = DispatchQueue(label: "AudioInputCapture", qos: .userInitiated)
    private var onSamples: (([Float]) -> Void)?
    /// Everything recorded so far, on `queue`.
    private var recorded: [Float] = []
    private var isTornDown = false

    /// Opens `deviceID`, or the system's microphone if it is nil or can't be
    /// selected, which beats not recording at all.
    init(deviceID: AudioDeviceID?, chunkSize: Int) throws {
        let unit = try Self.makeUnit()
        do {
            // Input on, output off: the unit only records.
            var on: UInt32 = 1
            var off: UInt32 = 0
            try Self.set(kAudioOutputUnitProperty_EnableIO, of: unit, scope: kAudioUnitScope_Input, element: 1, to: &on)
            try Self.set(kAudioOutputUnitProperty_EnableIO, of: unit, scope: kAudioUnitScope_Output, element: 0, to: &off)
            try Self.selectDevice(deviceID, of: unit)

            var deviceFormat = AudioStreamBasicDescription()
            try Self.get(kAudioUnitProperty_StreamFormat, of: unit, scope: kAudioUnitScope_Input, element: 1, into: &deviceFormat)
            guard deviceFormat.mChannelsPerFrame > 0, deviceFormat.mSampleRate > 0 else {
                throw Self.noDevice
            }

            // Floats, one buffer per channel, at the device's own rate.
            var clientFormat = AudioStreamBasicDescription(
                mSampleRate: deviceFormat.mSampleRate,
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,
                mBytesPerPacket: 4,
                mFramesPerPacket: 1,
                mBytesPerFrame: 4,
                mChannelsPerFrame: deviceFormat.mChannelsPerFrame,
                mBitsPerChannel: 32,
                mReserved: 0
            )
            try Self.set(kAudioUnitProperty_StreamFormat, of: unit, scope: kAudioUnitScope_Output, element: 1, to: &clientFormat)

            var maximumFrames: UInt32 = 0
            try Self.get(kAudioUnitProperty_MaximumFramesPerSlice, of: unit, scope: kAudioUnitScope_Global, element: 0, into: &maximumFrames)

            let capacity = max(Int(maximumFrames), 4_096)
            sampleRate = deviceFormat.mSampleRate
            self.capacity = capacity
            channels = (0..<Int(deviceFormat.mChannelsPerFrame)).map { _ in
                UnsafeMutablePointer<Float>.allocate(capacity: capacity)
            }
        } catch {
            AudioComponentInstanceDispose(unit)
            throw error
        }

        self.unit = unit
        self.chunkSize = chunkSize
        // A chunk short by one sample plus the longest render.
        pending = .allocate(capacity: chunkSize + capacity)
        buffers = AudioBufferList.allocate(maximumBuffers: channels.count)
        for (index, channel) in channels.enumerated() {
            buffers[index] = AudioBuffer(
                mNumberChannels: 1,
                mDataByteSize: UInt32(capacity * MemoryLayout<Float>.size),
                mData: UnsafeMutableRawPointer(channel)
            )
        }
    }

    deinit {
        // The unit calls back into this object until it is disposed of.
        tearDown()
        channels.forEach { $0.deallocate() }
        buffers.unsafeMutablePointer.deallocate()
        pending.deallocate()
    }

    /// Starts recording; `onSamples` gets the microphone's audio as it comes,
    /// mixed down to mono, on a queue of its own. Closes the device if this
    /// throws.
    func start(onSamples: @escaping @Sendable ([Float]) -> Void) throws {
        self.onSamples = onSamples

        var callback = AURenderCallbackStruct(
            inputProc: { refCon, flags, timestamp, bus, frameCount, _ in
                Unmanaged<AudioInputCapture>.fromOpaque(refCon)
                    .takeUnretainedValue()
                    .render(flags: flags, timestamp: timestamp, bus: bus, frameCount: frameCount)
            },
            inputProcRefCon: Unmanaged.passUnretained(self).toOpaque()
        )
        do {
            try Self.set(kAudioOutputUnitProperty_SetInputCallback, of: unit, scope: kAudioUnitScope_Global, element: 0, to: &callback)
            try Self.check(AudioUnitInitialize(unit), "set up the microphone")
            try Self.check(AudioOutputUnitStart(unit), "start the microphone")
        } catch {
            stop()
            throw error
        }
    }

    /// Stops recording and closes the device. Samples already on their way
    /// to `onSamples` may still arrive.
    func stop() {
        guard tearDown(), pendingCount > 0 else { return }
        // The last samples, too few for a chunk; the unit no longer renders.
        let tail = Array(UnsafeBufferPointer(start: pending, count: pendingCount))
        pendingCount = 0
        queue.async { [self] in
            recorded.append(contentsOf: tail)
        }
    }

    /// The whole recording, mixed down to mono; complete once `stop()` has
    /// returned.
    func recordedSamples() -> [Float] {
        queue.sync { recorded }
    }

    /// The samples recorded so far from index `start` on, but no more than
    /// the last `limit`, mixed down to mono; and how many there are in all.
    func samples(from start: Int, atMost limit: Int) -> (samples: [Float], total: Int) {
        queue.sync {
            let from = max(start, recorded.count - limit, 0)
            return (from < recorded.count ? Array(recorded[from...]) : [], recorded.count)
        }
    }

    /// Whether this call closed the device.
    @discardableResult
    private func tearDown() -> Bool {
        guard !isTornDown else { return false }
        isTornDown = true
        AudioOutputUnitStop(unit)
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
        return true
    }

    /// On Core Audio's real-time thread.
    private func render(
        flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
        timestamp: UnsafePointer<AudioTimeStamp>,
        bus: UInt32,
        frameCount: UInt32
    ) -> OSStatus {
        let frames = Int(frameCount)
        guard frames <= capacity else { return kAudioUnitErr_TooManyFramesToProcess }

        for index in channels.indices {
            buffers[index].mDataByteSize = UInt32(frames * MemoryLayout<Float>.size)
        }
        let status = AudioUnitRender(unit, flags, timestamp, bus, frameCount, buffers.unsafeMutablePointer)
        guard status == noErr else { return status }

        let mono = pending + pendingCount
        let length = vDSP_Length(frames)
        mono.update(from: channels[0], count: frames)
        if channels.count > 1 {
            for channel in channels.dropFirst() {
                vDSP_vadd(mono, 1, channel, 1, mono, 1, length)
            }
            var scale = 1 / Float(channels.count)
            vDSP_vsmul(mono, 1, &scale, mono, 1, length)
        }
        pendingCount += frames
        guard pendingCount >= chunkSize else { return noErr }

        let chunk = Array(UnsafeBufferPointer(start: pending, count: pendingCount))
        pendingCount = 0
        queue.async { [self] in
            recorded.append(contentsOf: chunk)
            onSamples?(chunk)
        }
        return noErr
    }

    private static func makeUnit() throws -> AudioUnit {
        var description = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        guard let component = AudioComponentFindNext(nil, &description) else {
            throw cannotOpen
        }
        var unit: AudioUnit?
        try check(AudioComponentInstanceNew(component, &unit), "open the microphone")
        guard let unit else {
            throw cannotOpen
        }
        return unit
    }

    private static func selectDevice(_ deviceID: AudioDeviceID?, of unit: AudioUnit) throws {
        if var deviceID,
           (try? set(kAudioOutputUnitProperty_CurrentDevice, of: unit, scope: kAudioUnitScope_Global, element: 0, to: &deviceID)) != nil {
            return
        }
        guard var defaultDevice = AudioInputDevices.defaultInputID() else {
            throw noDevice
        }
        try set(kAudioOutputUnitProperty_CurrentDevice, of: unit, scope: kAudioUnitScope_Global, element: 0, to: &defaultDevice)
    }

    private static func set<T>(
        _ property: AudioUnitPropertyID,
        of unit: AudioUnit,
        scope: AudioUnitScope,
        element: AudioUnitElement,
        to value: inout T
    ) throws {
        try check(
            AudioUnitSetProperty(unit, property, scope, element, &value, UInt32(MemoryLayout<T>.size)),
            "set up the microphone"
        )
    }

    private static func get<T>(
        _ property: AudioUnitPropertyID,
        of unit: AudioUnit,
        scope: AudioUnitScope,
        element: AudioUnitElement,
        into value: inout T
    ) throws {
        var size = UInt32(MemoryLayout<T>.size)
        try check(AudioUnitGetProperty(unit, property, scope, element, &value, &size), "set up the microphone")
    }

    private static func check(_ status: OSStatus, _ action: String) throws {
        guard status == noErr else {
            throw Failure(errorDescription: "Could not \(action) (error \(status)).")
        }
    }
}
