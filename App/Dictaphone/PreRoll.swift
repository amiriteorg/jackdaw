@preconcurrency import AVFoundation

/// Keeps the last few seconds the microphone heard, in memory only, while the dictaphone is
/// open and waiting. When recording starts they are written in front of it, so the moment
/// before the button was pressed is in the file too.
///
/// Nothing is written to disk until a recording starts; stopping drops the buffer. The
/// microphone runs while this is armed, so iOS shows its microphone indicator.
@MainActor
final class PreRoll {
    let seconds: Double
    private let engine = AVAudioEngine()
    private let ring: Ring
    private(set) var sampleRate: Double = 0

    init(seconds: Double) {
        self.seconds = seconds
        ring = Ring(capacity: Int(seconds * AudioRecorder.sampleRate))
    }

    /// Starts listening. The audio session must already be set up for recording.
    func start() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw AudioRecorder.RecorderError.couldNotStart }
        sampleRate = format.sampleRate
        ring.reset(capacity: Int(seconds * format.sampleRate))
        Self.installTap(on: input, format: format, ring: ring)
        engine.prepare()
        try engine.start()
    }

    /// Stops listening and returns what was kept (mono, oldest first).
    func take() -> [Float] {
        stop()
        return ring.snapshot()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    /// Writes `samples` as a WAV in the dictaphone's own format, so it can be joined to the
    /// recording that follows.
    static func write(_ samples: [Float], sampleRate: Double, to url: URL, settings: [String: Any]) throws {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else {
            throw AudioRecorder.RecorderError.couldNotStart
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: buffer)
    }

    /// The tap runs on the audio thread: built outside the main actor so it carries no
    /// main-actor isolation.
    nonisolated private static func installTap(on input: AVAudioInputNode, format: AVAudioFormat, ring: Ring) {
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in
            guard let channel = buffer.floatChannelData?[0] else { return }
            ring.append(channel, count: Int(buffer.frameLength))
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
