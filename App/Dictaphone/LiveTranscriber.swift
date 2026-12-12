@preconcurrency import AVFoundation
import JackdawKit
import Observation
@preconcurrency import Speech

/// A transcript while the dictaphone records, made on the iPhone only.
///
/// It listens to the microphone through its own engine tap, next to the recorder, and never
/// touches the recorded file. Speech recognition is told to stay on the device; where the
/// language has no on-device model it says so and does nothing, rather than fall back to
/// Apple's servers.
@MainActor @Observable
final class LiveTranscriber {
    enum State: Equatable {
        case starting, listening
        /// Can't run, with the reason in plain words. The recording is unaffected.
        case unavailable(String)
    }

    private(set) var state: State = .starting
    /// Text settled so far, then the words still being recognised.
    private(set) var settledText = ""
    private(set) var pendingText = ""

    private let locale: Locale
    private let engine = AVAudioEngine()
    private let feed = Feed()
    private var recognizer: SFSpeechRecognizer?
    private var task: SFSpeechRecognitionTask?
    /// Where in the recording the engine started, so word times line up with the file (the
    /// pre-roll is in front of it).
    private var fileOffset: TimeInterval = 0
    /// Seconds of audio fed before the current recognition request began.
    private var requestStart: TimeInterval = 0
    private var settled: [Transcript.Segment] = []
    private var pending: [Transcript.Segment] = []
    private var finishing: CheckedContinuation<Void, Never>?
    private var running = false
    /// Requests in a row that failed within moments, without a word: past a few, give up
    /// rather than spin. (A long silence also ends a request in an error; that one counts not.)
    private var failures = 0
    private var requestBegan = Date()

    init(locale: Locale = .current) { self.locale = locale }

    var text: String { [settledText, pendingText].filter { !$0.isEmpty }.joined(separator: " ") }

    /// Plain words for a locale ("English (United Kingdom)").
    static func name(of locale: Locale) -> String {
        Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
    }

    /// Whether on-device recognition exists for `locale`, without asking for anything.
    static func onDeviceAvailable(for locale: Locale = .current) -> Bool {
        SFSpeechRecognizer(locale: locale)?.supportsOnDeviceRecognition ?? false
    }

    /// `fileTime` is the recording's own clock. It is read when the engine starts, not when
    /// this is called: the permission prompt and set-up come first, and word times count
    /// from the engine's start.
    func start(fileTime: @escaping @MainActor () -> TimeInterval) async {
        var status = SFSpeechRecognizer.authorizationStatus()
        if status == .notDetermined {
            status = await withCheckedContinuation { continuation in
                // @Sendable: called back off the main actor, which this class is isolated to;
                // an inherited isolation would trap there.
                SFSpeechRecognizer.requestAuthorization { @Sendable in continuation.resume(returning: $0) }
            }
        }
        guard status == .authorized else {
            state = .unavailable("Speech recognition is off for Jackdaw. Turn it on in Settings › Jackdaw.")
            return
        }
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else {
            state = .unavailable("On-device transcription isn't available for \(Self.name(of: locale)). Nothing is sent to a server, so there is no live transcript.")
            return
        }
        self.recognizer = recognizer
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            state = .unavailable("The live transcript couldn't reach the microphone. The recording is unaffected.")
            return
        }
        Self.installTap(on: input, format: format, feed: feed)
        engine.prepare()
        do {
            fileOffset = fileTime()
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            state = .unavailable("The live transcript couldn't start next to the recorder. The recording is unaffected.")
            return
        }
        running = true
        beginRequest()
        state = .listening
    }

    /// After an interruption: the recorder resumed, so listen again. The gap counts in
    /// neither, so word times still line up with the file.
    func resume() {
        guard running, !engine.isRunning else { return }
        try? engine.start()
    }

    /// Stops listening and gives back what was recognised, word times counted from the start
    /// of the recording. Waits a moment for the last words to settle.
    func finish() async -> Transcript? {
        guard running else { return nil }
        running = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        feed.current?.endAudio()
        if task != nil {
            await withCheckedContinuation { continuation in
                finishing = continuation
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(2))
                    self?.resumeFinishing()
                }
            }
        }
        task?.cancel()
        task = nil
        let segments = settled + pending
        let text = text
        guard !text.isEmpty else { return nil }
        return Transcript(text: text, localeIdentifier: locale.identifier, createdAt: Date(), onDevice: true,
                          sourceSHA256: "", segments: segments)
    }

    /// Stops without keeping anything (the recording failed to start).
    func cancel() {
        running = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        task?.cancel()
        task = nil
    }

    private func resumeFinishing() {
        finishing?.resume()
        finishing = nil
    }

    /// One recognition request at a time. On-device recognition ends a request after a long
    /// stretch or a pause; a new one picks up from where the audio is.
    private func beginRequest() {
        guard let recognizer else { return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.taskHint = .dictation
        requestStart = feed.begin(request)
        requestBegan = Date()
        let offset = fileOffset + requestStart
        task = recognizer.recognitionTask(with: request) { @Sendable [weak self] result, error in
            let words = result.map { result in
                result.bestTranscription.segments.map {
                    Transcript.Segment(text: $0.substring, start: offset + $0.timestamp, duration: $0.duration, confidence: $0.confidence)
                }
            }
            let text = result?.bestTranscription.formattedString ?? ""
            let final = result?.isFinal ?? false
            let failed = error != nil
            Task { @MainActor in self?.receive(words: words, text: text, final: final, failed: failed) }
        }
    }

    private func receive(words: [Transcript.Segment]?, text: String, final: Bool, failed: Bool) {
        if let words {
            pending = words
            pendingText = text
        }
        guard final || failed else { return }
        failures = failed && pending.isEmpty && Date().timeIntervalSince(requestBegan) < 2 ? failures + 1 : 0
        settled += pending
        settledText = [settledText, pendingText].filter { !$0.isEmpty }.joined(separator: " ")
        pending = []
        pendingText = ""
        task = nil
        if running, failures >= 3 {
            cancel()
            state = .unavailable("The live transcript stopped. The recording is unaffected; you can transcribe it afterwards.")
        } else if running {
            beginRequest()
        } else {
            resumeFinishing()
        }
    }

    nonisolated private static func installTap(on input: AVAudioInputNode, format: AVAudioFormat, feed: Feed) {
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in
            feed.append(buffer)
        }
    }
}

/// Hands the audio thread's buffers to the current recognition request, mixed to mono (the
/// recogniser wants one voice channel), and counts how much audio has gone by.
private final class Feed: @unchecked Sendable {
    // @unchecked: `request` and `frames` are read and written only under `lock`.
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var frames: Double = 0
    private var rate: Double = 48_000

    var current: SFSpeechAudioBufferRecognitionRequest? { lock.withLock { request } }

    /// Makes `request` the one fed from now on; returns the seconds fed before it.
    func begin(_ request: SFSpeechAudioBufferRecognitionRequest) -> TimeInterval {
        lock.withLock {
            self.request?.endAudio()
            self.request = request
            return frames / rate
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        let mono = Self.mono(buffer)
        lock.withLock {
            rate = buffer.format.sampleRate
            frames += Double(buffer.frameLength)
            request?.append(mono)
        }
    }

    private static func mono(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer {
        let channels = Int(buffer.format.channelCount)
        guard channels > 1, let data = buffer.floatChannelData,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: buffer.format.sampleRate, channels: 1, interleaved: false),
              let mono = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength) else { return buffer }
        mono.frameLength = buffer.frameLength
        let out = mono.floatChannelData![0]
        for frame in 0..<Int(buffer.frameLength) {
            var sum: Float = 0
            for channel in 0..<channels { sum += data[channel][frame] }
            out[frame] = sum / Float(channels)
        }
        return mono
    }
}
