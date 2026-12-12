import Accelerate
import CoreAudio
import Foundation

@MainActor
final class AudioRecorderService {
    enum AudioRecorderError: LocalizedError {
        case alreadyRecording
        /// Stopped before the microphone was open.
        case stoppedWhileStarting

        var errorDescription: String? {
            switch self {
            case .alreadyRecording:
                "Recording is already in progress."
            case .stoppedWhileStarting:
                "Recording stopped before the microphone was open."
            }
        }
    }

    private var capture: AudioInputCapture?
    private var isRecording: Bool { capture != nil }
    /// The microphone being opened, until a start takes it.
    private var opening: Task<AudioInputCapture, Error>?
    /// Counts the starts: only the latest one takes the microphone.
    private var startCount = 0
    /// `stopRecording` came while the microphone was opening; it's closed
    /// as soon as it's open, unless another start comes first.
    private var isStopRequested = false
    /// The level of each buffer, and the shape of its spectrum; see
    /// SpectrumAnalyzer.
    var onLevelChanged: ((Double, SpectrumBands) -> Void)?

    /// Records from `inputDeviceID`, or from the system's microphone.
    /// Returns once the microphone is open, which for a Bluetooth headset
    /// switching to its microphone can take seconds; the main thread is free
    /// meanwhile. A start while a stopped one is still opening the
    /// microphone takes it over rather than open it twice. Throws
    /// `stoppedWhileStarting` when `stopRecording` or a later start came
    /// first.
    func startRecording(inputDeviceID: AudioDeviceID?) async throws {
        guard !isRecording else {
            throw AudioRecorderError.alreadyRecording
        }

        startCount += 1
        let start = startCount
        isStopRequested = false
        let opening = opening ?? Task {
            try await AudioInputStall.run {
                try Self.startCapture(inputDeviceID: inputDeviceID) { [weak self] level, bands in
                    Task { @MainActor in
                        self?.showLevel(level, bands: bands)
                    }
                }
            } discardingLateResult: { capture in
                capture.stop()
            }
        }
        self.opening = opening

        let result = await opening.result
        // A later start waits for the same microphone and takes it.
        guard start == startCount else {
            throw AudioRecorderError.stoppedWhileStarting
        }
        self.opening = nil
        let capture = try result.get()
        guard !isStopRequested else {
            isStopRequested = false
            // Off the main thread: closing can hang as opening can.
            Task.detached {
                try? AudioInputStall.run { capture.stop() }
            }
            throw AudioRecorderError.stoppedWhileStarting
        }
        self.capture = capture
    }

    func stopRecording() -> RecordedAudio {
        if opening != nil {
            isStopRequested = true
        }
        guard let capture else {
            return Self.speechAudio([], sampleRate: RecordedAudio.speechSampleRate)
        }

        self.capture = nil
        // The samples are already collected; a stall only costs the restart
        // and the last few milliseconds.
        try? AudioInputStall.run {
            capture.stop()
        }
        onLevelChanged?(0, .zero)

        // Resampled once here so the VAD and the decoders all get audio at
        // their native rate instead of each converting the whole recording.
        return Self.speechAudio(capture.recordedSamples(), sampleRate: capture.sampleRate)
    }

    /// The recording so far from `start` seconds on, but no more than its
    /// last `limit` seconds, at the speech rate, and where the recording
    /// ends, in seconds; empty when nothing is being recorded. Copied and
    /// resampled off the main actor.
    func recordedAudio(from start: TimeInterval, atMost limit: TimeInterval) async -> (audio: RecordedAudio, end: TimeInterval) {
        guard let capture else {
            return (Self.speechAudio([], sampleRate: RecordedAudio.speechSampleRate), 0)
        }
        return await Task.detached(priority: .userInitiated) {
            let rate = capture.sampleRate
            let (samples, total) = capture.samples(from: Int(start * rate), atMost: Int(limit * rate))
            return (Self.speechAudio(samples, sampleRate: rate), Double(total) / rate)
        }.value
    }

    /// `samples` at the rate the VAD and the decoders take.
    nonisolated private static func speechAudio(_ samples: [Float], sampleRate: Double) -> RecordedAudio {
        RecordedAudio(samples: samples, sampleRate: sampleRate).resampled(to: RecordedAudio.speechSampleRate)
    }

    private func showLevel(_ level: Double, bands: SpectrumBands) {
        // Buffers queued before the capture stopped.
        guard isRecording else { return }
        onLevelChanged?(level, bands)
    }

    /// Everything that talks to the device, which is what may hang.
    nonisolated private static func startCapture(
        inputDeviceID: AudioDeviceID?,
        onBuffer: @escaping @Sendable (_ level: Double, _ bands: SpectrumBands) -> Void
    ) throws -> AudioInputCapture {
        let capture = try AudioInputCapture(deviceID: inputDeviceID, chunkSize: SpectrumAnalyzer.size)
        let analyzer = SpectrumAnalyzer(sampleRate: capture.sampleRate)
        try capture.start { samples in
            onBuffer(level(of: samples), analyzer?.bands(of: samples) ?? .zero)
        }
        return capture
    }

    nonisolated private static func level(of samples: [Float]) -> Double {
        guard !samples.isEmpty else { return 0 }

        let rms = vDSP.rootMeanSquare(samples)
        let noiseFloor: Float = 0.018
        let usableRange: Float = 0.16
        let gated = max(0, rms - noiseFloor)
        // Loudness is perceived roughly logarithmically; the curve lifts quiet
        // speech while silence below the noise floor stays at zero.
        return pow(Double(min(1, gated / usableRange)), 0.6)
    }
}
