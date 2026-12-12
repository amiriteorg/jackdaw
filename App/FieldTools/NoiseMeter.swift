@preconcurrency import AVFoundation
import JackdawKit
import Observation
import UIKit

/// The sound level meter and its noise log.
///
/// Listens in `.measurement` mode, which turns off the system's automatic gain control and
/// voice processing, so levels follow the sound rather than a gain the system chose. Shows
/// the A-weighted level (Fast), Leq and Lmax. All of it is approximate: the reference is a
/// nominal one, phone microphones aren't calibrated, and the person can add an offset.
///
/// "Log noise" keeps one reading per second and keeps running with the screen locked (the
/// app declares background audio). With clips on, a level that stays above the threshold
/// for the chosen time saves a clip, signed like a dictaphone recording, starting a few
/// seconds before the loud stretch. Ending the log saves it as a signed capture.
///
/// A singleton: a log must outlive the screen that started it (locking the phone closes the
/// library, and the tools with it).
@MainActor @Observable
final class NoiseMeter {
    static let shared = NoiseMeter()

    /// Seconds of sound kept ahead of a clip's loud stretch.
    static let leadInSeconds = 5
    static let holdChoices = [3, 5, 10, 30, 60]
    /// A clip ends after this many quiet seconds in a row, or at `maxClipSeconds`.
    static let releaseSeconds = 5
    static let maxClipSeconds = 120
    /// The graph shows the last two minutes.
    static let graphSeconds = 120

    // MARK: Settings (kept between launches; not identifying)

    var calibrationOffset: Double {
        didSet {
            defaults.set(calibrationOffset, forKey: "noiseCalibrationOffset")
            processor?.setOffset(calibrationOffset)
            resetStatistics()
        }
    }
    var clipsEnabled: Bool { didSet { defaults.set(clipsEnabled, forKey: "noiseClips") } }
    var threshold: Double { didSet { defaults.set(threshold, forKey: "noiseThreshold") } }
    var holdSeconds: Int { didSet { defaults.set(holdSeconds, forKey: "noiseHoldSeconds") } }

    // MARK: State

    private(set) var isRunning = false
    private(set) var isLogging = false
    /// A call, another app or playback has the audio; readings resume when it ends.
    private(set) var isInterrupted = false
    /// The Fast A-weighted level now; nil before the first samples.
    private(set) var level: Double?
    /// Readings of the last `graphSeconds`, for the graph.
    private(set) var recent: [NoiseReading] = []
    /// Leq and Lmax since the meter started, the statistics were reset, or the log began.
    private(set) var leq: Double?
    private(set) var lmax: Double?
    private(set) var measuredSeconds = 0
    private(set) var logStartedAt: Date?
    private(set) var clipActive = false
    private(set) var clipsSaved = 0
    private(set) var markers: [Double] = []
    /// Why the meter can't run, or what went wrong, in plain words.
    private(set) var problem: String?
    private(set) var notice: String?
    private(set) var inputName = ""
    /// The screen is dark (discreet): no Live Activity either.
    private(set) var dark = false

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var processor: NoiseProcessor?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var fakeTask: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private let liveActivity = RecordingActivityController()
    @ObservationIgnored private var viewers = 0
    @ObservationIgnored private var meterStartedAt = Date()
    @ObservationIgnored private var energy = 0.0
    @ObservationIgnored private var energyCount = 0
    @ObservationIgnored private var logReadings: [NoiseReading] = []
    @ObservationIgnored private var logClips: [NoiseLog.Clip] = []
    @ObservationIgnored private var logStartSecond = 0
    @ObservationIgnored private var interruptions = 0
    @ObservationIgnored private var logFolder: String?

    private init() {
        calibrationOffset = defaults.object(forKey: "noiseCalibrationOffset") as? Double ?? 0
        clipsEnabled = defaults.object(forKey: "noiseClips") as? Bool ?? false
        threshold = defaults.object(forKey: "noiseThreshold") as? Double ?? 55
        holdSeconds = (defaults.object(forKey: "noiseHoldSeconds") as? Int).flatMap { Self.holdChoices.contains($0) ? $0 : nil } ?? 10
        let center = NotificationCenter.default
        // The Live Activity's buttons, shared with the dictaphone.
        observers.append(center.addObserver(forName: .jackdawStopRecording, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if NoiseMeter.shared.isLogging { NoiseMeter.shared.stopLogging() } }
        })
        observers.append(center.addObserver(forName: .jackdawMarkRecording, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if NoiseMeter.shared.isLogging { NoiseMeter.shared.mark() } }
        })
    }

    #if DEBUG
    /// UI tests (`-JackdawFakeNoise`, debug builds only): a steady 1 kHz tone near 94 dB
    /// instead of the microphone, so a log and a clip can be made in the Simulator.
    static var isFake: Bool { ProcessInfo.processInfo.arguments.contains("-JackdawFakeNoise") }
    #else
    static let isFake = false
    #endif

    // MARK: Screens

    /// A screen showing the meter appeared: listen while any is on screen.
    func viewerAppeared(_ model: AppModel) {
        self.model = model
        viewers += 1
        if !isRunning { Task { await start() } }
    }

    func viewerDisappeared() {
        viewers = max(0, viewers - 1)
        // Give a screen that replaces this one (a push, a sheet) the moment to appear.
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            if viewers == 0, !isLogging { stop() }
        }
    }

    // MARK: Listening

    func start() async {
        guard !isRunning else { return }
        problem = nil
        let broker = MicrophoneBroker.shared
        if let refusal = broker.refusal(for: .noiseMeter) {
            problem = refusal
            return
        }
        if !Self.isFake {
            guard await AVAudioApplication.requestRecordPermission() else {
                problem = "Microphone access is off. Turn it on in Settings › Jackdaw."
                return
            }
            // Asking can take a while; someone may have taken the microphone meanwhile.
            if let refusal = broker.refusal(for: .noiseMeter) {
                problem = refusal
                return
            }
        }
        guard !isRunning else { return }
        broker.claim(.noiseMeter)
        do {
            let processor: NoiseProcessor
            if Self.isFake {
                processor = NoiseProcessor(sampleRate: 48_000, offset: calibrationOffset)
                inputName = "Test tone"
                startFakeInput(processor)
            } else {
                let session = AVAudioSession.sharedInstance()
                // No Bluetooth options: HFP would drop the microphone to 16 kHz narrowband.
                try session.setCategory(.record, mode: .measurement)
                try session.setPreferredSampleRate(AudioRecorder.sampleRate)
                try session.setActive(true)
                inputName = AudioRecorder.describe(session.currentRoute.inputs.first)
                let engine = AVAudioEngine()
                let format = engine.inputNode.outputFormat(forBus: 0)
                guard format.sampleRate > 0, format.channelCount > 0 else { throw AudioRecorder.RecorderError.couldNotStart }
                processor = NoiseProcessor(sampleRate: format.sampleRate, offset: calibrationOffset)
                Self.installTap(on: engine.inputNode, format: format, processor: processor)
                engine.prepare()
                try engine.start()
                self.engine = engine
                observeSession()
            }
            self.processor = processor
            meterStartedAt = Date()
            isRunning = true
            resetStatistics()
            recent = []
            startPolling()
        } catch {
            engine?.inputNode.removeTap(onBus: 0)
            engine?.stop()
            engine = nil
            broker.release(.noiseMeter)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            problem = "The microphone could not start (\(error.localizedDescription))."
        }
    }

    /// Stops listening. A running log is saved first.
    func stop() {
        if isLogging { stopLogging() }
        pollTask?.cancel()
        pollTask = nil
        fakeTask?.cancel()
        fakeTask = nil
        sessionObserversOff()
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        processor = nil
        let wasRunning = isRunning
        isRunning = false
        isInterrupted = false
        level = nil
        if wasRunning, !Self.isFake {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        MicrophoneBroker.shared.release(.noiseMeter)
    }

    /// Starts Leq, Lmax and the time over.
    func resetStatistics() {
        energy = 0
        energyCount = 0
        leq = nil
        lmax = nil
        measuredSeconds = 0
    }

    // MARK: Logging

    func startLogging() {
        guard isRunning, !isLogging, let processor, let model else { return }
        notice = nil
        problem = nil
        logStartedAt = Date()
        logStartSecond = processor.nextSecond
        logReadings = []
        logClips = []
        markers = []
        clipsSaved = 0
        interruptions = 0
        let folder = model.settings.captureFolder.trimmingCharacters(in: .whitespacesAndNewlines)
        logFolder = folder.isEmpty ? nil : folder
        resetStatistics()
        if clipsEnabled {
            processor.startClips(NoiseTrigger(threshold: threshold, holdSeconds: holdSeconds,
                                              releaseSeconds: Self.releaseSeconds, maxClipSeconds: Self.maxClipSeconds),
                                 leadIn: Self.leadInSeconds, folder: model.scratch, fileSettings: Self.fileSettings(processor.sampleRate))
        }
        isLogging = true
        if model.settings.liveActivity, !dark { liveActivity.start(mode: "Noise log", at: logStartedAt ?? Date()) }
    }

    /// Ends the log and saves it (and any clip still being made) for signing.
    func stopLogging() {
        guard isLogging, let processor, let started = logStartedAt else { return }
        processor.stopClips(discard: false)
        poll()
        isLogging = false
        clipActive = false
        liveActivity.end()
        save(log: makeLog(started: started, ended: Date(), sampleRate: processor.sampleRate))
        logStartedAt = nil
        if viewers == 0 { stop() }
    }

    /// A moment marked in the log (from the meter, or the Live Activity's Mark).
    func mark() {
        guard isLogging, let started = logStartedAt else { return }
        markers.append((Date().timeIntervalSince(started) * 10).rounded() / 10)
        liveActivity.update(markers: markers.count)
    }

    /// After a wipe: stop without saving anything, and remove a clip being written.
    func discard() {
        processor?.stopClips(discard: true)
        _ = processor?.drain().finished.map { try? FileManager.default.removeItem(at: $0.url) }
        isLogging = false
        clipActive = false
        logStartedAt = nil
        logReadings = []
        markers = []
        liveActivity.end()
        setDark(false)
        stop()
    }

    /// Discreet: a dark screen and nothing on the Lock Screen or in the Dynamic Island, as
    /// the dictaphone does. No sound, light or vibration either way.
    func setDark(_ on: Bool) {
        guard on != dark else { return }
        dark = on
        if on {
            liveActivity.end()
        } else if isLogging, model?.settings.liveActivity == true, let started = logStartedAt {
            liveActivity.start(mode: "Noise log", at: started)
            liveActivity.update(markers: markers.count)
        }
    }

    // MARK: Readings

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.poll()
                // A tenth of a second for the needle in front; once a second behind the lock.
                let front = UIApplication.shared.applicationState == .active
                try? await Task.sleep(for: .milliseconds(front ? 100 : 1000))
            }
        }
    }

    private func poll() {
        guard let processor else { return }
        let snapshot = processor.drain()
        if let now = snapshot.level { level = now }
        for reading in snapshot.readings { take(reading) }
        for clip in snapshot.finished { submit(clip) }
        clipActive = snapshot.clipActive
        if let failure = snapshot.failure { problem = "A clip couldn't be saved (\(failure))." }
    }

    private func take(_ reading: NoiseReading) {
        recent.append(reading)
        if let first = recent.first, reading.second - first.second >= Self.graphSeconds {
            recent.removeAll { reading.second - $0.second >= Self.graphSeconds }
        }
        if isLogging {
            guard reading.second >= logStartSecond else { return }
            logReadings.append(NoiseLog.rounded(NoiseReading(second: reading.second - logStartSecond, leq: reading.leq, lmax: reading.lmax)))
        }
        energy += pow(10, reading.leq / 10)
        energyCount += 1
        leq = 10 * log10(energy / Double(energyCount))
        lmax = max(lmax ?? reading.lmax, reading.lmax)
        measuredSeconds += 1
    }

    // MARK: Saving

    private func makeLog(started: Date, ended: Date, sampleRate: Double) -> NoiseLog {
        let here = model?.captureContext(at: started, location: nil, settings: [:])
        return NoiseLog(startedAt: started, endedAt: ended, calibrationOffset: calibrationOffset, sampleRate: sampleRate,
                        deviceModel: here?.deviceModel ?? DeviceInfo.modelIdentifier, systemVersion: here?.systemVersion ?? "",
                        appVersion: here?.appVersion ?? "", input: inputName,
                        threshold: clipsEnabled ? threshold : nil, holdSeconds: clipsEnabled ? holdSeconds : nil,
                        readings: logReadings, markers: markers, clips: logClips)
    }

    /// What every saved file says about how it was measured, signed into it.
    private func commonSettings(sampleRate: Double) -> [String: String] {
        var settings = [
            "origin": "sound level meter",
            "measurement": "A-weighted sound level; approximate (phone microphone, not calibrated)",
            "calibration_offset_db": String(format: "%.1f", calibrationOffset),
            "reference": String(format: "full-scale sine read as %.0f dB before calibration", SoundLevel.nominalFullScale),
            "sample_rate_hz": String(Int(sampleRate)),
            "audio_session_mode": Self.isFake ? "test tone (debug build)" : "measurement (no AGC or voice processing)"
        ]
        if !inputName.isEmpty { settings["input"] = inputName }
        if interruptions > 0 {
            settings["interruptions"] = "\(interruptions) (readings paused, e.g. by a call; those seconds are missing)"
        }
        return settings
    }

    private func save(log: NoiseLog) {
        guard let model else { return }
        let file = model.newScratchURL(extension: MediaFormat.svg.fileExtension)
        var settings = commonSettings(sampleRate: log.sampleRate)
        settings["readings"] = "\(log.readings.count), one per second (LAeq 1 s, LAFmax)"
        if let leq = log.leq { settings["leq_dba"] = String(format: "%.1f", leq) }
        if let lmax = log.lmax { settings["lmax_dba"] = String(format: "%.1f", lmax) }
        settings["clips"] = log.threshold.map { String(format: "%d saved; level at or above %.0f dBA for %d s", log.clips.count, $0, log.holdSeconds ?? 0) } ?? "off"
        let csv = log.csv()
        settings["csv_sha256"] = Hashing.sha256Hex(of: Data(csv.utf8))
        do {
            try Data(log.svg().utf8).write(to: file, options: .atomic)
        } catch {
            problem = "The noise log couldn't be written (\(error.localizedDescription))."
            return
        }
        var context = model.captureContext(at: log.startedAt, location: nil, duration: log.duration, settings: settings,
                                           markers: log.markers)
        context.folder = logFolder
        context.walkthroughStep = nil
        context.libraryTitle = "Noise log" + (log.leq.map { String(format: ", Leq %.0f dBA", $0) } ?? "")
        model.submit(file: file, kind: .log, format: .svg, context: context) { [weak self] failure in
            if let failure {
                self?.problem = "The noise log is kept on this iPhone but couldn't be queued for signing (\(failure.localizedDescription)). Jackdaw will try again."
            } else {
                self?.notice = "Noise log saved · signing"
            }
        }
    }

    private func submit(_ clip: NoiseProcessor.FinishedClip) {
        guard let model, let started = logStartedAt else {
            try? FileManager.default.removeItem(at: clip.url)
            return
        }
        let offset = clip.startSecond - Double(logStartSecond)
        var settings = commonSettings(sampleRate: clip.sampleRate)
        settings["encoding"] = "linear PCM, uncompressed"
        settings["bit_depth"] = String(AudioRecorder.bitDepth)
        settings["channels"] = "1"
        settings["origin"] = "noise log clip"
        settings["trigger"] = String(format: "level at or above %.0f dBA for %d s (approximate)", threshold, holdSeconds)
        settings["lead_in_seconds"] = String(Self.leadInSeconds)
        var context = model.captureContext(at: started.addingTimeInterval(offset), location: nil, duration: clip.seconds,
                                           settings: settings)
        context.folder = logFolder
        context.walkthroughStep = nil
        context.libraryTitle = String(format: "Noise clip, Lmax %.0f dBA", clip.peak)
        model.submit(file: clip.url, kind: .audio, format: .wav, context: context) { [weak self] failure in
            if let failure { self?.problem = "A clip is kept on this iPhone but couldn't be queued for signing (\(failure.localizedDescription))." }
        }
        logClips.append(NoiseLog.Clip(start: max(0, offset), seconds: clip.seconds))
        clipsSaved += 1
    }

    /// The dictaphone's file format (24-bit linear PCM, mono) at the input's rate.
    static func fileSettings(_ sampleRate: Double) -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: AudioRecorder.bitDepth,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
    }

    // MARK: Audio session

    /// A call or another app pauses the input; a route or category change (a headset, a
    /// recording played in the library) stops the engine. Resume when it can, and keep the
    /// readings on the clock so the missing seconds show as missing.
    private func observeSession() {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            MainActor.assumeIsolated {
                let meter = NoiseMeter.shared
                switch type {
                case .began:
                    if !meter.isInterrupted { meter.interruptions += 1 }
                    meter.isInterrupted = true
                case .ended: meter.resume(rebuild: false)
                default: break
                }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: .main) { _ in
            MainActor.assumeIsolated { NoiseMeter.shared.resume(rebuild: false) }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: .main) { _ in
            MainActor.assumeIsolated { NoiseMeter.shared.resume(rebuild: true) }
        })
        if let engine {
            observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { _ in
                MainActor.assumeIsolated { NoiseMeter.shared.resume(rebuild: false) }
            })
        }
    }

    private func sessionObserversOff() {
        // Keep the two Live Activity observers made at init.
        let session = observers.dropFirst(2)
        session.forEach(NotificationCenter.default.removeObserver)
        observers.removeLast(session.count)
    }

    private func resume(rebuild: Bool) {
        guard isRunning, !Self.isFake, let processor else { return }
        if let engine, engine.isRunning, !rebuild { return }
        let session = AVAudioSession.sharedInstance()
        // Don't take the session back from playback in the library: wait for it to end
        // (it hands the session back as it found it, and this runs again).
        guard session.category == .record || session.category == .playAndRecord else {
            if !isInterrupted { interruptions += 1 }
            isInterrupted = true
            return
        }
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        do {
            try session.setActive(true)
            let next = rebuild ? AVAudioEngine() : (engine ?? AVAudioEngine())
            let format = next.inputNode.outputFormat(forBus: 0)
            guard format.channelCount > 0, format.sampleRate == processor.sampleRate else {
                throw AudioRecorder.RecorderError.couldNotResume
            }
            processor.resync(toSecond: Int(Date().timeIntervalSince(meterStartedAt)))
            Self.installTap(on: next.inputNode, format: format, processor: processor)
            next.prepare()
            try next.start()
            if engine !== next {
                engine = next
                sessionObserversOff()
                observeSession()
            }
            isInterrupted = false
        } catch {
            if !isInterrupted { interruptions += 1 }
            isInterrupted = true
        }
    }

    /// The tap runs on the audio thread: built outside the main actor so it carries no
    /// main-actor isolation.
    nonisolated private static func installTap(on input: AVAudioInputNode, format: AVAudioFormat, processor: NoiseProcessor) {
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            guard let channel = buffer.floatChannelData?[0] else { return }
            processor.process(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        }
    }

    private func startFakeInput(_ processor: NoiseProcessor) {
        fakeTask = Task.detached(priority: .userInitiated) {
            var phase = 0.0
            let chunk = 2400, rate = 48_000.0, step = 2 * Double.pi * 1000 / rate
            var samples = [Float](repeating: 0, count: chunk)
            while !Task.isCancelled {
                for i in 0..<chunk {
                    samples[i] = Float(0.05 * sin(phase))
                    phase += step
                }
                phase = phase.truncatingRemainder(dividingBy: 2 * .pi)
                samples.withUnsafeBufferPointer { processor.process($0) }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }
}

/// The audio-thread side of the meter: A-weighted levels, the readings not yet collected,
/// and the clip being written. Shared with the main actor under a lock.
final class NoiseProcessor: @unchecked Sendable {
    struct FinishedClip: Sendable {
        var url: URL
        /// Seconds on the meter's clock where the clip begins.
        var startSecond: Double
        var seconds: Double
        var sampleRate: Double
        /// The highest Fast level heard during the clip.
        var peak: Double
    }

    struct Snapshot {
        var level: Double?
        var readings: [NoiseReading]
        var finished: [FinishedClip]
        var clipActive: Bool
        var failure: String?
    }

    let sampleRate: Double
    private let lock = NSLock()
    private var meter: LevelMeter
    private var secondOffset = 0
    private var heard = false
    private var readings: [NoiseReading] = []
    private var finished: [FinishedClip] = []
    private var failure: String?

    private var trigger: NoiseTrigger?
    private var leadIn = 0
    private var folder: URL?
    private var fileSettings: [String: Any] = [:]
    private var ring: [Float] = []
    private var head = 0
    private var filled = 0
    private var writer: AVAudioFile?
    private var writerURL: URL?
    private var writerStart = 0.0
    private var writerFrames = 0
    private var writerPeak = 0.0

    init(sampleRate: Double, offset: Double) {
        self.sampleRate = sampleRate
        meter = LevelMeter(sampleRate: sampleRate, offset: offset)
    }

    /// The meter-clock second the next reading will carry.
    var nextSecond: Int { lock.withLock { meter.elapsedSeconds + secondOffset } }

    func setOffset(_ offset: Double) { lock.withLock { meter.offset = offset } }

    /// After a gap: the next reading carries `second`, so the gap shows as missing seconds.
    func resync(toSecond second: Int) {
        lock.withLock {
            let next = meter.elapsedSeconds + secondOffset
            if second > next { secondOffset += second - next }
        }
    }

    func startClips(_ trigger: NoiseTrigger, leadIn: Int, folder: URL, fileSettings: [String: Any]) {
        lock.withLock {
            self.trigger = trigger
            self.leadIn = leadIn
            self.folder = folder
            self.fileSettings = fileSettings
            ring = [Float](repeating: 0, count: max(1, Int(Double(trigger.holdSeconds + leadIn) * sampleRate)))
            head = 0
            filled = 0
        }
    }

    /// Ends clip making; a clip being written is finished (or, with `discard`, deleted).
    func stopClips(discard: Bool) {
        lock.withLock {
            if discard, let url = writerURL {
                writer = nil
                writerURL = nil
                try? FileManager.default.removeItem(at: url)
            } else {
                closeClip()
            }
            trigger = nil
            ring = []
            filled = 0
        }
    }

    func drain() -> Snapshot {
        lock.withLock {
            defer {
                readings = []
                finished = []
                failure = nil
            }
            return Snapshot(level: heard ? meter.level : nil, readings: readings, finished: finished,
                            clipActive: writer != nil, failure: failure)
        }
    }

    func process(_ samples: UnsafeBufferPointer<Float>) {
        guard samples.count > 0 else { return }
        lock.withLock {
            heard = true
            let done = meter.process(samples)
            if trigger != nil {
                append(toRing: samples)
                if writer != nil { write(samples) }
            }
            for var reading in done {
                reading.second += secondOffset
                readings.append(reading)
                guard var current = trigger else { continue }
                if writer != nil { writerPeak = max(writerPeak, reading.lmax) }
                switch current.feed(reading.leq) {
                case .start(let loudFor): openClip(endingAt: reading.second + 1, loudFor: loudFor, peak: reading.lmax)
                case .stop: closeClip()
                case nil: break
                }
                trigger = current
            }
        }
    }

    // Called with the lock held.

    private func append(toRing samples: UnsafeBufferPointer<Float>) {
        guard !ring.isEmpty else { return }
        for sample in samples {
            ring[head] = sample
            head = (head + 1) % ring.count
        }
        filled = min(ring.count, filled + samples.count)
    }

    private func openClip(endingAt second: Int, loudFor: Int, peak: Double) {
        guard let folder else { return }
        let wanted = min(filled, Int(Double(loudFor + leadIn) * sampleRate))
        let start = (head - wanted + ring.count) % ring.count
        let lead = (0..<wanted).map { ring[(start + $0) % ring.count] }
        let url = folder.appendingPathComponent("\(UUID().uuidString).wav")
        do {
            let file = try AVAudioFile(forWriting: url, settings: fileSettings, commonFormat: .pcmFormatFloat32, interleaved: false)
            writer = file
            writerURL = url
            writerFrames = 0
            writerStart = Double(second) - Double(wanted) / sampleRate
            writerPeak = peak
            lead.withUnsafeBufferPointer { write($0) }
        } catch {
            failure = error.localizedDescription
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func write(_ samples: UnsafeBufferPointer<Float>) {
        guard let writer, samples.count > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: writer.processingFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0], let base = samples.baseAddress else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        channel.update(from: base, count: samples.count)
        do {
            try writer.write(from: buffer)
            writerFrames += samples.count
        } catch {
            failure = error.localizedDescription
        }
    }

    private func closeClip() {
        guard let writer, let url = writerURL else { return }
        writer.close()
        self.writer = nil
        writerURL = nil
        if writerFrames > 0 {
            finished.append(FinishedClip(url: url, startSecond: writerStart, seconds: Double(writerFrames) / sampleRate,
                                         sampleRate: sampleRate, peak: writerPeak))
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
