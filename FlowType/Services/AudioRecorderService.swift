import Accelerate
import CoreAudio
import Foundation

@MainActor
final class AudioRecorderService {
    enum AudioRecorderError: LocalizedError {
        case alreadyRecording

        var errorDescription: String? {
            switch self {
            case .alreadyRecording:
                "Recording is already in progress."
            }
        }
    }

    private var capture: AudioInputCapture?
    private var isRecording: Bool { capture != nil }
    /// The level of each buffer, and the shape of its spectrum; see
    /// SpectrumAnalyzer.
    var onLevelChanged: ((Double, SpectrumBands) -> Void)?

    /// Records from `inputDeviceID`, or from the system's microphone.
    func startRecording(inputDeviceID: AudioDeviceID?) throws {
        guard !isRecording else {
            throw AudioRecorderError.alreadyRecording
        }

        let capture = try AudioInputStall.run {
            try Self.startCapture(inputDeviceID: inputDeviceID) { [weak self] level, bands in
                Task { @MainActor in
                    self?.showLevel(level, bands: bands)
                }
            }
        } discardingLateResult: { capture in
            capture.stop()
        }

        self.capture = capture
    }

    func stopRecording() -> RecordedAudio {
        guard let capture else {
            return RecordedAudio(samples: [], sampleRate: RecordedAudio.speechSampleRate)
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
        return RecordedAudio(samples: capture.recordedSamples(), sampleRate: capture.sampleRate)
            .resampled(to: RecordedAudio.speechSampleRate)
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
