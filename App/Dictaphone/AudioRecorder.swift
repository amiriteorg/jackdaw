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
    /// A call or another app has the microphone; recording resumes when it ends.
    private(set) var isInterrupted = false

    private var recorder: AVAudioRecorder?
    private var meterTask: Task<Void, Never>?
    private var completion: ((Result<(URL, TimeInterval, [String: String]), Error>) -> Void)?
    private var settingsDescription: [String: String] = [:]
    /// Between the shutter and the recorder running (permission and session set-up await),
    /// so a second tap can't start a second recorder.
    private var starting = false
    /// Calls and other audio interruptions during this recording.
    private var interruptions = 0
    /// The file's own length, read just before stopping (the recorder resets it to 0).
    private var recordedSeconds: TimeInterval?
    private var interruptionObserver: NSObjectProtocol?

    static let sampleRate = 48_000.0
    static let bitDepth = 24

    func start(to url: URL, completion: @escaping (Result<(URL, TimeInterval, [String: String]), Error>) -> Void) async {
        guard !isRecording, !starting else { return }
        starting = true
        defer { starting = false }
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
            interruptions = 0
            recordedSeconds = nil
            isRecording = true
            startMetering()
            observeInterruptions()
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
        recordedSeconds = recorder?.currentTime
        recorder?.stop()
    }

    /// A call (or another app taking the audio session) pauses the recorder, and it does not
    /// resume by itself. Resume when the interruption ends, and note it in the signed
    /// settings, so the file says it has a gap.
    private func observeInterruptions() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance(), queue: .main
        ) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            MainActor.assumeIsolated {
                guard let self, let recorder = self.recorder else { return }
                switch type {
                case .began:
                    self.isInterrupted = true
                    self.interruptions += 1
                    self.settingsDescription["interruptions"] = "\(self.interruptions) (recording paused, e.g. by a call; the file has no audio for those spans)"
                case .ended:
                    self.isInterrupted = false
                    try? AVAudioSession.sharedInstance().setActive(true)
                    if !recorder.isRecording { _ = recorder.record() }
                default: break
                }
            }
        }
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
        // The file's length, not the wall clock: they differ after an interruption.
        let duration = recordedSeconds ?? startedAt.map { Date().timeIntervalSince($0) } ?? 0
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        interruptionObserver = nil
        recorder = nil
        isRecording = false
        isInterrupted = false
        startedAt = nil
        level = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        let completion = completion
        self.completion = nil
        if successfully, let url {
            completion?(.success((url, duration, settingsDescription)))
        } else {
            completion?(.failure(error ?? RecorderError.stoppedEarly))
        }
    }

    enum RecorderError: LocalizedError {
        case permissionDenied, couldNotStart, stoppedEarly
        var errorDescription: String? {
            switch self {
            case .permissionDenied: "Microphone access is off. Turn it on in Settings › Jackdaw."
            case .couldNotStart: "The recording could not start."
            case .stoppedEarly: "The recorder stopped unexpectedly."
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
