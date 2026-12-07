@preconcurrency import AVFoundation
import JackdawKit
import Observation

/// The dictaphone: uncompressed 24-bit/48 kHz PCM, recorded in `.measurement` mode,
/// which turns off the system's automatic gain control, noise suppression and voice
/// processing. What is in the file is what the microphone heard.
///
/// Recording continues with the screen locked (the app declares background audio).
@MainActor @Observable
final class AudioRecorder: NSObject {
    private(set) var isRecording = false
    private(set) var startedAt: Date?
    /// Average power of the last meter reading, 0…1.
    private(set) var level: Float = 0
    private(set) var inputName = ""

    private var recorder: AVAudioRecorder?
    private var meterTask: Task<Void, Never>?
    private var completion: ((Result<(URL, TimeInterval, [String: String]), Error>) -> Void)?
    private var settingsDescription: [String: String] = [:]

    static let sampleRate = 48_000.0
    static let bitDepth = 24

    func start(to url: URL, completion: @escaping (Result<(URL, TimeInterval, [String: String]), Error>) -> Void) async {
        guard await AVAudioApplication.requestRecordPermission() else {
            completion(.failure(RecorderError.permissionDenied))
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            // No Bluetooth options: HFP would drop the microphone to 16 kHz narrowband.
            try session.setCategory(.record, mode: .measurement)
            try session.setPreferredSampleRate(Self.sampleRate)
            try session.setActive(true)
            inputName = Self.describe(session.currentRoute.inputs.first)

            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: Self.sampleRate,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: Self.bitDepth,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
            let recorder = try AVAudioRecorder(url: url, settings: settings)
            recorder.isMeteringEnabled = true
            recorder.delegate = self
            guard recorder.record() else { throw RecorderError.couldNotStart }

            self.recorder = recorder
            self.completion = completion
            settingsDescription = [
                "encoding": "linear PCM, uncompressed",
                "sample_rate_hz": String(Int(session.sampleRate)),
                "bit_depth": String(Self.bitDepth),
                "channels": "1",
                "audio_session_mode": "measurement (no AGC or voice processing)",
                "input": inputName
            ]
            startedAt = Date()
            isRecording = true
            startMetering()
        } catch {
            completion(.failure(error))
        }
    }

    /// Seconds recorded so far, from the recorder's own clock.
    var currentTime: TimeInterval { recorder?.currentTime ?? 0 }

    /// A readable name for the input in use (the system's port names are internal codes).
    static func describe(_ port: AVAudioSessionPortDescription?) -> String {
        guard let port else { return "" }
        switch port.portType {
        case .builtInMic: return "iPhone microphone"
        case .headsetMic: return "Headset microphone"
        case .lineIn: return "Line in"
        case .usbAudio: return port.portName.isEmpty ? "USB microphone" : port.portName
        default: return port.portName
        }
    }

    func stop() {
        recorder?.stop()
    }

    private func startMetering() {
        meterTask?.cancel()
        meterTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let recorder = self.recorder else { return }
                recorder.updateMeters()
                let db = recorder.averagePower(forChannel: 0)
                self.level = max(0, min(1, (db + 60) / 60))
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    private func finish(successfully: Bool, error: Error?) {
        meterTask?.cancel()
        let url = recorder?.url
        let duration = startedAt.map { Date().timeIntervalSince($0) } ?? 0
        recorder = nil
        isRecording = false
        startedAt = nil
        level = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        let completion = completion
        self.completion = nil
        if successfully, let url {
            completion?(.success((url, duration, settingsDescription)))
        } else {
            completion?(.failure(error ?? RecorderError.couldNotStart))
        }
    }

    enum RecorderError: LocalizedError {
        case permissionDenied, couldNotStart
        var errorDescription: String? {
            switch self {
            case .permissionDenied: "Microphone access is off. Turn it on in Settings › Jackdaw."
            case .couldNotStart: "The recording could not start."
            }
        }
    }
}

extension AudioRecorder: AVAudioRecorderDelegate {
    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor in self.finish(successfully: flag, error: nil) }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        let message = error?.localizedDescription
        Task { @MainActor in self.finish(successfully: false, error: message.map { CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: $0]) }) }
    }
}
