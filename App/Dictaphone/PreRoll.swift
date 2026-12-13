@preconcurrency import AVFoundation

/// Keeps the last few seconds the microphone heard, in memory only, while the dictaphone is
/// open and waiting. When recording starts they are written in front of it, so the moment
/// before the button was pressed is in the file too.
///
/// Nothing is written to disk until a recording starts; stopping drops the buffer. The
/// microphone runs while this is armed, so iOS shows its microphone indicator.
/// Started on the dictaphone's audio-session queue (starting an engine blocks) and read on
/// the main actor afterwards; never used from two threads at once.
final class PreRoll: @unchecked Sendable {
    let seconds: Double
    /// Channels wanted: 2 when the dictaphone records stereo. What is kept is never more than
    /// the input delivers, and a stereo recording drops a pre-roll that came in mono.
    let wantedChannels: Int
    private let engine = AVAudioEngine()
    private let ring: Ring
    private(set) var sampleRate: Double = 0
    private(set) var channels = 1

    init(seconds: Double, channels: Int = 1) {
        self.seconds = seconds
        wantedChannels = max(1, channels)
        ring = Ring(capacity: Int(seconds * AudioRecorder.sampleRate) * max(1, channels))
    }

    /// Starts listening. The audio session must already be set up for recording.
    func start() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw AudioRecorder.RecorderError.couldNotStart }
        sampleRate = format.sampleRate
        channels = min(wantedChannels, Int(format.channelCount))
        ring.reset(capacity: Int(seconds * format.sampleRate) * channels)
        Self.installTap(on: input, format: format, channels: channels, ring: ring)
        engine.prepare()
        try engine.start()
    }

    /// Stops listening and returns what was kept (frames interleaved, oldest first).
    func take() -> [Float] {
        stop()
        return ring.snapshot()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    /// Writes interleaved `samples` as a WAV in the dictaphone's own format, so it can be
    /// joined to the recording that follows.
    static func write(_ samples: [Float], channels: Int = 1, sampleRate: Double, to url: URL, settings: [String: Any]) throws {
        let frames = samples.count / max(1, channels)
        guard frames > 0,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: AVAudioChannelCount(channels), interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else {
            throw AudioRecorder.RecorderError.couldNotStart
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        for channel in 0..<channels {
            let out = buffer.floatChannelData![channel]
            for frame in 0..<frames { out[frame] = samples[frame * channels + channel] }
        }
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: buffer)
        // Buffered: close before the join reads it back.
        file.close()
    }

    /// The tap runs on the audio thread: built outside the main actor so it carries no
    /// main-actor isolation.
    nonisolated private static func installTap(on input: AVAudioInputNode, format: AVAudioFormat, channels: Int, ring: Ring) {
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in
            guard let data = buffer.floatChannelData else { return }
            let frames = Int(buffer.frameLength)
            if channels == 1 {
                ring.append(data[0], count: frames)
            } else {
                var interleaved = [Float](repeating: 0, count: frames * channels)
                for frame in 0..<frames {
                    for channel in 0..<channels { interleaved[frame * channels + channel] = data[channel][frame] }
                }
                interleaved.withUnsafeBufferPointer { ring.append($0.baseAddress!, count: interleaved.count) }
            }
        }
    }
}

/// A fixed-size sample ring shared between the audio thread and the main actor.
private final class Ring: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Float]
    private var head = 0
    private var filled = 0

    init(capacity: Int) { storage = Array(repeating: 0, count: max(1, capacity)) }

    func reset(capacity: Int) {
        lock.withLock {
            storage = Array(repeating: 0, count: max(1, capacity))
            head = 0
            filled = 0
        }
    }

    func append(_ samples: UnsafePointer<Float>, count: Int) {
        lock.withLock {
            for i in 0..<count {
                storage[head] = samples[i]
                head = (head + 1) % storage.count
            }
            filled = min(storage.count, filled + count)
        }
    }

    func snapshot() -> [Float] {
        lock.withLock {
            let start = (head - filled + storage.count) % storage.count
            return (0..<filled).map { storage[(start + $0) % storage.count] }
        }
    }
}
