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
    private(set) var isStarting = false
    /// Calls and other audio interruptions during this recording.
    private var interruptions = 0
    /// The file's own length, read just before stopping (the recorder resets it to 0).
    private var recordedSeconds: TimeInterval?
    /// Interruptions and media-services resets, while recording.
    private var sessionObservers: [NSObjectProtocol] = []
    /// Listening before the button is pressed (Settings › Pre-roll), when armed.
    private var preRoll: PreRoll?
    /// The pre-roll written for this recording, joined in front of it when it stops.
    private var preRollFile: (url: URL, seconds: TimeInterval)?
    /// True while the pre-roll is listening.
    private(set) var isPreRolling = false

    #if DEBUG
    static let debugMediaReset = Notification.Name("JackdawDebugMediaServicesReset")
    #endif

    static let sampleRate = 48_000.0
    static let bitDepth = 24

    private static let fileSettings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: sampleRate,
        AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: bitDepth,
        AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false
    ]

    private static func configureSession() throws -> AVAudioSession {
        let session = AVAudioSession.sharedInstance()
        // No Bluetooth options: HFP would drop the microphone to 16 kHz narrowband.
        try session.setCategory(.record, mode: .measurement)
        try session.setPreferredSampleRate(sampleRate)
        try session.setActive(true)
        return session
    }

    /// Starts keeping the last `seconds` in memory. Only with microphone permission already
    /// given: arming never asks.
    func armPreRoll(seconds: Double) {
        guard !isRecording, !isStarting, preRoll == nil, AVAudioApplication.shared.recordPermission == .granted,
              MicrophoneBroker.shared.claim(.preRoll) else { return }
        do {
            _ = try Self.configureSession()
            let roll = PreRoll(seconds: seconds)
            try roll.start()
            preRoll = roll
            isPreRolling = true
        } catch {
            disarmPreRoll()
        }
    }

    func disarmPreRoll() {
        preRoll?.stop()
        preRoll = nil
        isPreRolling = false
        MicrophoneBroker.shared.release(.preRoll)
        // Not while the sound level meter has the session: deactivating it would stop the meter.
        if !isRecording, !isStarting, MicrophoneBroker.shared.holder == nil {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    func start(to url: URL, completion: @escaping (Result<(URL, TimeInterval, [String: String]), Error>) -> Void) async {
        guard !isRecording, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        // Only one user of the microphone at a time; the pre-roll hands over below. Refuse
        // before asking for permission, and again after (asking can take a while).
        if let holder = MicrophoneBroker.shared.holder, holder != .preRoll, holder != .dictaphone {
            completion(.failure(RecorderError.microphoneBusy))
            return
        }
        guard await AVAudioApplication.requestRecordPermission() else {
            completion(.failure(RecorderError.permissionDenied))
            return
        }
        if let holder = MicrophoneBroker.shared.holder, holder != .preRoll, holder != .dictaphone {
            completion(.failure(RecorderError.microphoneBusy))
            return
        }
        MicrophoneBroker.shared.release(.preRoll)
        MicrophoneBroker.shared.claim(.dictaphone)
        // Take what the pre-roll kept before the recorder claims the microphone.
        preRollFile = nil
        if let roll = preRoll {
            let samples = roll.take()
            let rate = roll.sampleRate
            preRoll = nil
            isPreRolling = false
            if !samples.isEmpty, rate == Self.sampleRate {
                let file = Self.tempURL(for: url, suffix: "preroll")
                if (try? PreRoll.write(samples, sampleRate: rate, to: file, settings: Self.fileSettings)) != nil {
                    preRollFile = (file, Double(samples.count) / rate)
                }
            }
        }
        do {
            let session = try Self.configureSession()
            inputName = Self.describe(session.currentRoute.inputs.first)

            let recorder = try AVAudioRecorder(url: url, settings: Self.fileSettings)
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
            // The clock and markers count from the start of the pre-roll.
            startedAt = Date().addingTimeInterval(-(preRollFile?.seconds ?? 0))
            interruptions = 0
            recordedSeconds = nil
            isRecording = true
            startMetering()
            observeInterruptions()
            #if DEBUG
            // UI tests: iOS resetting its media services mid-recording, which the Simulator
            // can't be made to do. (Posting the system's own notice hangs AVFoundation, which
            // also listens for it, so a stand-in notice goes to the same handler.)
            if ProcessInfo.processInfo.arguments.contains("-JackdawUITestMediaReset") {
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    NotificationCenter.default.post(name: Self.debugMediaReset, object: nil)
                }
            }
            #endif
        } catch {
            if let file = preRollFile?.url { try? FileManager.default.removeItem(at: file) }
            preRollFile = nil
            MicrophoneBroker.shared.release(.dictaphone)
            completion(.failure(error))
        }
    }

    /// Seconds recorded so far, from the recorder's own clock.
    var currentTime: TimeInterval { (recorder?.currentTime ?? 0) + (preRollFile?.seconds ?? 0) }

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
    /// settings, so the file says it has a gap. If it can't resume, or iOS resets its media
    /// services (the recorder is gone then), end the recording and keep what was written.
    private func observeInterruptions() {
        let center = NotificationCenter.default
        let reset: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.endEarly(.mediaServicesReset, fileClosed: false) }
        }
        sessionObservers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification,
                                                   object: AVAudioSession.sharedInstance(), queue: .main, using: reset))
        #if DEBUG
        sessionObservers.append(center.addObserver(forName: Self.debugMediaReset, object: nil, queue: .main, using: reset))
        #endif
        sessionObservers.append(center.addObserver(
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
                    let active = (try? AVAudioSession.sharedInstance().setActive(true)) != nil
                    if !active || !(recorder.isRecording || recorder.record()) {
                        self.endEarly(.couldNotResume, fileClosed: true)
                    }
                default: break
                }
            }
        })
    }

    /// Ends a recording the recorder can't continue. `fileClosed`: stop the recorder so it
    /// writes a whole file (it is still usable); otherwise it is gone and the file is taken
    /// as it is on disk.
    private func endEarly(_ reason: RecorderError, fileClosed: Bool) {
        guard let recorder else { return }
        recorder.delegate = nil
        if fileClosed {
            recordedSeconds = recorder.currentTime
            recorder.stop()
        } else {
            recordedSeconds = nil
        }
        finish(successfully: false, error: reason, keepPreRoll: fileClosed)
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

    /// `keepPreRoll`: join the pre-roll even though the recording ended badly (its file is whole).
    private func finish(successfully: Bool, error: Error?, keepPreRoll: Bool = false) {
        meterTask?.cancel()
        let url = recorder?.url
        // The file's length, not the wall clock: they differ after an interruption.
        var duration = recordedSeconds ?? startedAt.map { Date().timeIntervalSince($0) } ?? 0
        sessionObservers.forEach(NotificationCenter.default.removeObserver)
        sessionObservers = []
        recorder = nil
        isRecording = false
        isInterrupted = false
        startedAt = nil
        level = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        MicrophoneBroker.shared.release(.dictaphone)
        let completion = completion
        self.completion = nil
        if let (file, seconds) = preRollFile {
            preRollFile = nil
            if successfully || keepPreRoll, let url { duration = joinPreRoll(file, seconds: seconds, to: url) ?? duration }
            try? FileManager.default.removeItem(at: file)
        }
        if successfully, let url {
            completion?(.success((url, duration, settingsDescription)))
        } else {
            // With the settings it was recorded with, so a partial is signed with them.
            let reason = (error ?? RecorderError.stoppedEarly).localizedDescription
            completion?(.failure(RecordingEndedEarly(reason: reason, settings: settingsDescription)))
        }
    }

    /// A file made on the way to the recording at `url`, kept apart from the recordings so
    /// launch recovery never takes it for one.
    private static func tempURL(for url: URL, suffix: String) -> URL {
        let folder = ScratchRecovery.tempFolder(in: url.deletingLastPathComponent())
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(url.deletingPathExtension().lastPathComponent)
            .appendingPathExtension("\(suffix).wav")
    }

    /// Puts the pre-roll in front of the recording, in place. Returns the joined length, or
    /// nil (recording kept as it was) if the join failed.
    private func joinPreRoll(_ file: URL, seconds: TimeInterval, to url: URL) -> TimeInterval? {
        let joined = Self.tempURL(for: url, suffix: "joined")
        do {
            let length = try AudioEditor.joinWAV(file, url, to: joined)
            _ = try FileManager.default.replaceItemAt(url, withItemAt: joined)
            settingsDescription["pre_roll"] = String(format: "%.1f s heard before Record was pressed, joined in front; a fraction of a second at the join may be missing", seconds)
            return length
        } catch {
            try? FileManager.default.removeItem(at: joined)
            settingsDescription["pre_roll"] = "kept \(Int(seconds)) s but could not join it: \(error.localizedDescription)"
            return nil
        }
    }

    enum RecorderError: LocalizedError {
        case permissionDenied, couldNotStart, stoppedEarly, couldNotResume, mediaServicesReset, microphoneBusy
        var errorDescription: String? {
            switch self {
            case .microphoneBusy: "The sound level meter is using the microphone. Stop it in Pocket tools › Sound level first."
            case .couldNotResume: "the recording could not resume after an interruption"
            case .mediaServicesReset: "iOS reset its audio services"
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
