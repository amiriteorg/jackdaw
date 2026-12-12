@preconcurrency import AVFoundation
import JackdawKit
import Observation

/// Plays a recording through AVAudioEngine, so speed (pitch kept), "Voice boost" and a pitch
/// preview can sit between the file and the speaker. The file is opened for reading only:
/// nothing here can change it.
@MainActor @Observable
final class RecordingPlayer {
    private(set) var time: Double = 0
    private(set) var duration: Double = 0
    private(set) var isPlaying = false
    /// Why the recording can't be played, when it can't.
    private(set) var failure: String?
    /// 0.5…2; the time-pitch unit keeps the voice at its own pitch.
    var rate: Float = 1 { didSet { timePitch.rate = rate } }
    /// Speech EQ and compression on what is heard; off by default.
    var voiceBoost = false { didSet { VoiceBoost.set(voiceBoost, eq: eq, compressor: compressor) } }
    /// For previewing a disguised copy before it is made; 0 otherwise.
    var pitchSemitones: Double = 0 { didSet { timePitch.pitch = Float(pitchSemitones * 100) } }

    static let rates: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private let eq = VoiceBoost.makeEQ()
    private let compressor = VoiceBoost.makeCompressor()
    private var file: AVAudioFile?
    private var sampleRate: Double = 48_000
    /// The frame the scheduled stretch starts at; the player counts from there.
    private var segmentStart: AVAudioFramePosition = 0
    private var scheduled = false
    /// Bumped on every reschedule, so the end of a stretch that was replaced is ignored.
    private var generation = 0
    private var ticker: Task<Void, Never>?
    private var previousAudio: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?

    init(url: URL) {
        do {
            let file = try AVAudioFile(forReading: url)
            let format = file.processingFormat
            self.file = file
            sampleRate = format.sampleRate
            duration = Double(file.length) / format.sampleRate
            [player, timePitch, eq, compressor].forEach(engine.attach)
            engine.connect(player, to: timePitch, format: format)
            engine.connect(timePitch, to: eq, format: format)
            engine.connect(eq, to: compressor, format: format)
            engine.connect(compressor, to: engine.mainMixerNode, format: format)
            VoiceBoost.set(false, eq: eq, compressor: compressor)
        } catch {
            failure = "This recording can't be played: \(error.localizedDescription)"
        }
    }

    func toggle() { isPlaying ? pause() : play() }

    func play() {
        guard file != nil, !isPlaying else { return }
        // The dictaphone leaves the session set to record only, where playback is silent.
        // Playing switches it; `stop` hands it back.
        let session = AVAudioSession.sharedInstance()
        if session.category != .playback {
            if previousAudio == nil { previousAudio = (session.category, session.mode, session.categoryOptions) }
            try? session.setCategory(.playback, mode: .spokenAudio)
            try? session.setActive(true)
        }
        if !engine.isRunning {
            do { try engine.start() } catch {
                failure = "Playback couldn't start: \(error.localizedDescription)"
                return
            }
        }
        if duration > 0, time >= duration - 0.05 { time = 0; scheduled = false }
        if !scheduled { schedule(from: time) }
        player.play()
        isPlaying = true
        startTicking()
    }

    func pause() {
        updateTime()
        player.pause()
        isPlaying = false
        ticker?.cancel()
    }

    func seek(to seconds: Double) {
        let target = max(0, min(seconds, duration))
        let wasPlaying = isPlaying
        time = target
        schedule(from: target)
        guard scheduled else {
            // At the end: nothing left to play.
            isPlaying = false
            ticker?.cancel()
            return
        }
        if wasPlaying, engine.isRunning { player.play() }
    }

    func skip(_ seconds: Double) {
        updateTime()
        seek(to: time + seconds)
    }

    /// Stops and hands back the audio session as it was.
    func stop() {
        pause()
        player.stop()
        scheduled = false
        engine.stop()
        if let previous = previousAudio {
            try? AVAudioSession.sharedInstance().setCategory(previous.0, mode: previous.1, options: previous.2)
            previousAudio = nil
        }
    }

    private func schedule(from seconds: Double) {
        guard let file else { return }
        generation += 1
        let current = generation
        player.stop()
        let start = min(max(0, AVAudioFramePosition((seconds * sampleRate).rounded())), file.length)
        segmentStart = start
        let frames = AVAudioFrameCount(file.length - start)
        guard frames > 0 else { scheduled = false; return }
        player.scheduleSegment(file, startingFrame: start, frameCount: frames, at: nil,
                               completionCallbackType: .dataPlayedBack) { @Sendable [weak self] _ in
            // Called on the audio thread: hop back to the main actor.
            Task { @MainActor in self?.reachedEnd(current) }
        }
        scheduled = true
    }

    private func reachedEnd(_ stretch: Int) {
        guard stretch == generation else { return }
        scheduled = false
        isPlaying = false
        ticker?.cancel()
        time = duration
    }

    private func startTicking() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                // A call or another app stops the engine; say it stopped.
                if !self.engine.isRunning { self.isPlaying = false; return }
                self.updateTime()
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    private func updateTime() {
        guard scheduled, let nodeTime = player.lastRenderTime, nodeTime.isSampleTimeValid,
              let playerTime = player.playerTime(forNodeTime: nodeTime) else { return }
        time = min(duration, Double(segmentStart + playerTime.sampleTime) / sampleRate)
    }
}
