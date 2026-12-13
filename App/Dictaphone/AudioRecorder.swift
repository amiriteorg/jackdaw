@preconcurrency import AVFoundation
import JackdawKit
import Observation

/// The dictaphone: uncompressed 24-bit/48 kHz PCM, recorded in `.measurement` mode,
/// which turns off the system's automatic gain control, noise suppression and voice
/// processing. What is in the file is what the microphone heard.
///
/// Recording continues with the screen locked (the app declares background audio).
///
/// Mono unless the person turns on stereo; then two channels where the built-in microphones
/// give them, with the layout signed into the file. A live transcript, when turned on, runs
/// beside the recorder on its own engine tap and never touches the file.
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
    /// The last few seconds of levels, for the scrolling waveform.
    private(set) var history = LevelHistory(seconds: 6, rate: 20)
    /// Channels in the recording under way: 2 only when stereo was asked for and given.
    private(set) var channels = 1
    /// Stereo was asked for but the input couldn't give it, so this recording is mono.
    private(set) var stereoUnavailable = false
    /// The transcript being made while recording, when turned on in Settings.
    private(set) var liveTranscriber: LiveTranscriber?
    /// Names given to markers during this recording, by marker index.
    private(set) var markerNames: [Int: String] = [:]
    /// What the last recording's notes were when it ended, read by whoever signs it.
    private(set) var lastNotes = DictaphoneNotes()
    /// The file is closed but the recording is still being handed over (the live transcript
    /// settles for up to a couple of seconds). No new recording starts meanwhile: the
    /// capture screen still holds this one's markers until its completion has read them.
    private(set) var isFinishing = false
    /// Stereo was set up on the session, so a mono recording has to undo it.
    /// Only touched on `sessionQueue`.
    nonisolated(unsafe) private static var stereoPreferred = false

    /// Audio-session work happens here, never on the main thread. Activating or deactivating
    /// the session and starting an engine block until the audio system answers, which took
    /// seconds while the camera was letting go of the microphone (a 6 s hang on opening the
    /// dictaphone). One serial queue also keeps them in the order they were asked for.
    nonisolated static let sessionQueue = DispatchQueue(label: "org.amirite.jackdaw.audio-session", qos: .userInitiated)

    nonisolated static func onSessionQueue<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            sessionQueue.async { continuation.resume(with: Result { try work() }) }
        }
    }

    /// What the session gives once active: read on `sessionQueue` with the activation.
    struct ActiveSession: Sendable {
        var input: String
        var sampleRate: Double
        var stereoLayout: String?
    }

    /// Sets up and activates the session for recording. On `sessionQueue`.
    nonisolated private static func activate(stereo: Bool) throws -> ActiveSession {
        let session = try configureSession(stereo: stereo)
        return ActiveSession(input: describe(session.currentRoute.inputs.first), sampleRate: session.sampleRate,
                             stereoLayout: stereoLayout(session))
    }

    /// Deactivates the session, letting other audio resume. Queued, not waited for.
    nonisolated static func deactivateSession() {
        sessionQueue.async { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }
    /// Arming in flight is abandoned when this moves on (disarmed, or a recording took over).
    private var armGeneration = 0

    #if DEBUG
    static let debugMediaReset = Notification.Name("JackdawDebugMediaServicesReset")
    #endif

    nonisolated static let sampleRate = 48_000.0
    nonisolated static let bitDepth = 24

    private static func fileSettings(channels: Int) -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: bitDepth,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
    }

    nonisolated private static func configureSession(stereo: Bool) throws -> AVAudioSession {
        let session = AVAudioSession.sharedInstance()
        // No Bluetooth options: HFP would drop the microphone to 16 kHz narrowband.
        try session.setCategory(.record, mode: .measurement)
        try session.setPreferredSampleRate(sampleRate)
        if stereo { preferStereo(session) } else { preferMono(session) }
        try session.setActive(true)
        return session
    }

    /// Asks for the built-in microphones' stereo pattern. Only when they are the input in
    /// use: a headset or USB microphone someone plugged in stays theirs.
    nonisolated private static func preferStereo(_ session: AVAudioSession) {
        let current = session.currentRoute.inputs.first?.portType
        guard current == nil || current == .builtInMic,
              let mic = session.availableInputs?.first(where: { $0.portType == .builtInMic }),
              let sources = mic.dataSources else { return }
        let stereo = sources.filter { $0.supportedPolarPatterns?.contains(.stereo) == true }
        guard let source = stereo.first(where: { $0.orientation == .front }) ?? stereo.first else { return }
        do {
            try source.setPreferredPolarPattern(.stereo)
            try mic.setPreferredDataSource(source)
            try session.setPreferredInput(mic)
            // The app is portrait only: left and right as the phone is held upright.
            try session.setPreferredInputOrientation(.portrait)
            stereoPreferred = true
        } catch {
            // Left as it was; the recording says it is mono.
        }
    }

    nonisolated private static func preferMono(_ session: AVAudioSession) {
        guard stereoPreferred else { return }
        stereoPreferred = false
        if let mic = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
            try? mic.preferredDataSource?.setPreferredPolarPattern(nil)
            try? mic.setPreferredDataSource(nil)
        }
        try? session.setPreferredInput(nil)
    }

    /// The stereo layout the session actually gives, read back after it is active; nil when
    /// it gives anything else.
    nonisolated private static func stereoLayout(_ session: AVAudioSession) -> String? {
        guard session.inputNumberOfChannels >= 2,
              let input = session.currentRoute.inputs.first, input.portType == .builtInMic,
              let source = input.selectedDataSource, source.selectedPolarPattern == .stereo else { return nil }
        return "stereo: channel 1 left, channel 2 right, from the built-in microphones (\(source.dataSourceName) data source, portrait input orientation)"
    }

    /// Starts keeping the last `seconds` in memory. Only with microphone permission already
    /// given: arming never asks.
    func armPreRoll(seconds: Double) {
        guard !isRecording, !isStarting, preRoll == nil, AVAudioApplication.shared.recordPermission == .granted,
              MicrophoneBroker.shared.claim(.preRoll) else { return }
        armGeneration += 1
        let generation = armGeneration
        let stereo = DictaphoneOptions.stereo
        Task {
            // Off the main thread: activating the session and starting the engine can block.
            let roll = try? await Self.onSessionQueue { () -> PreRoll in
                let active = try Self.activate(stereo: stereo)
                let roll = PreRoll(seconds: seconds, channels: stereo && active.stereoLayout != nil ? 2 : 1)
                try roll.start()
                return roll
            }
            // Disarmed, or a recording started, while this was setting up: let it go.
            guard generation == armGeneration, MicrophoneBroker.shared.holder == .preRoll, let roll else {
                if let roll { Self.sessionQueue.async { roll.stop() } }
                if generation == armGeneration { disarmPreRoll() }
                return
            }
            preRoll = roll
            isPreRolling = true
        }
    }

    func disarmPreRoll() {
        armGeneration += 1
        let roll = preRoll
        preRoll = nil
        isPreRolling = false
        MicrophoneBroker.shared.release(.preRoll)
        // Queued behind any arming still running, so the session is never left on.
        Self.sessionQueue.async { roll?.stop() }
        // Not while the sound level meter has the session: deactivating it would stop the meter.
        if !isRecording, !isStarting, MicrophoneBroker.shared.holder == nil {
            Self.deactivateSession()
        }
    }

    func start(to url: URL, completion: @escaping (Result<(URL, TimeInterval, [String: String]), Error>) -> Void) async {
        guard !isRecording, !isStarting, !isFinishing else { return }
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
        var kept: (samples: [Float], rate: Double, channels: Int)?
        armGeneration += 1
        if let roll = preRoll {
            kept = (roll.take(), roll.sampleRate, roll.channels)
            preRoll = nil
            isPreRolling = false
        }
        do {
            let stereo = DictaphoneOptions.stereo
            let session = try await Self.onSessionQueue { try Self.activate(stereo: stereo) }
            inputName = session.input
            let layout = stereo ? session.stereoLayout : nil
            channels = layout == nil ? 1 : 2
            stereoUnavailable = stereo && layout == nil
            // Joined only when it matches the recording; a mono pre-roll can't start a stereo file.
            if let kept, !kept.samples.isEmpty, kept.rate == Self.sampleRate, kept.channels == channels {
                let file = Self.tempURL(for: url, suffix: "preroll")
                if (try? PreRoll.write(kept.samples, channels: channels, sampleRate: kept.rate, to: file,
                                       settings: Self.fileSettings(channels: channels))) != nil {
                    preRollFile = (file, Double(kept.samples.count / channels) / kept.rate)
                }
            }

            let recorder = try AVAudioRecorder(url: url, settings: Self.fileSettings(channels: channels))
            recorder.isMeteringEnabled = true
            recorder.delegate = self
            guard recorder.record() else { throw RecorderError.couldNotStart }

            self.recorder = recorder
            self.completion = completion
            settingsDescription = [
                "encoding": "linear PCM, uncompressed",
                "sample_rate_hz": String(Int(session.sampleRate)),
                "bit_depth": String(Self.bitDepth),
                "channels": String(channels),
                "audio_session_mode": "measurement (no AGC or voice processing)",
                "input": inputName
            ]
            if let layout { settingsDescription["channel_layout"] = layout }
            if stereoUnavailable { settingsDescription["channel_layout"] = "mono: stereo was asked for, but this input doesn't give it" }
            // The clock and markers count from the start of the pre-roll.
            startedAt = Date().addingTimeInterval(-(preRollFile?.seconds ?? 0))
            interruptions = 0
            recordedSeconds = nil
            history.reset()
            markerNames = [:]
            lastNotes = DictaphoneNotes()
            isRecording = true
            startMetering()
            observeInterruptions()
            if DictaphoneOptions.liveTranscript {
                let live = LiveTranscriber()
                liveTranscriber = live
                Task { [weak self] in await live.start(fileTime: { self?.currentTime ?? 0 }) }
            }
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
            liveTranscriber?.cancel()
            liveTranscriber = nil
            MicrophoneBroker.shared.release(.dictaphone)
            completion(.failure(error))
        }
    }

    /// Seconds recorded so far, from the recorder's own clock.
    var currentTime: TimeInterval { (recorder?.currentTime ?? 0) + (preRollFile?.seconds ?? 0) }

    /// A readable name for the input in use (the system's port names are internal codes).
    nonisolated static func describe(_ port: AVAudioSessionPortDescription?) -> String {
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

    /// Names marker `index` of the recording under way (empty clears it).
    func nameMarker(_ index: Int, _ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        markerNames[index] = trimmed.isEmpty ? nil : trimmed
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
                    } else {
                        self.liveTranscriber?.resume()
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
                // The louder channel, so a voice on one side still shows.
                let db = (0..<self.channels).map { recorder.averagePower(forChannel: $0) }.max() ?? -160
                self.level = max(0, min(1, (db + 60) / 60))
                self.history.append(self.level)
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
        Self.deactivateSession()
        MicrophoneBroker.shared.release(.dictaphone)
        let completion = completion
        self.completion = nil
        if let (file, seconds) = preRollFile {
            preRollFile = nil
            if successfully || keepPreRoll, let url { duration = joinPreRoll(file, seconds: seconds, to: url) ?? duration }
            try? FileManager.default.removeItem(at: file)
        }
        let settings = settingsDescription
        let names = markerNames
        let deliver: (Transcript?) -> Void = { [weak self] transcript in
            self?.isFinishing = false
            self?.lastNotes = DictaphoneNotes(markerNames: names, transcript: transcript)
            if successfully, let url {
                completion?(.success((url, duration, settings)))
            } else {
                // With the settings it was recorded with, so a partial is signed with them.
                let reason = (error ?? RecorderError.stoppedEarly).localizedDescription
                completion?(.failure(RecordingEndedEarly(reason: reason, settings: settings)))
            }
        }
        if let live = liveTranscriber {
            // The file is already closed; only the hand-over waits (at most a couple of
            // seconds) for the last words to settle.
            liveTranscriber = nil
            isFinishing = true
            Task { deliver(await live.finish()) }
        } else {
            deliver(nil)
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
