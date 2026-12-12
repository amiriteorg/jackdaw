@preconcurrency import AVFoundation
import Foundation

/// "Voice boost" for listening: a speech EQ and a compressor in the player's engine. It acts
/// on what is played only; the file is read, never written.
public enum VoiceBoost {
    /// High-pass below speech, a little less boom, more presence where consonants live, then
    /// make-up gain for what the compressor takes off the peaks.
    public static func makeEQ() -> AVAudioUnitEQ {
        let eq = AVAudioUnitEQ(numberOfBands: 4)
        let bands: [(AVAudioUnitEQFilterType, Float, Float, Float)] = [
            (.highPass, 90, 0, 0.7),
            (.parametric, 250, -3, 1.0),
            (.parametric, 2_800, 6, 0.9),
            (.highShelf, 7_000, 2, 0.7)
        ]
        for (band, setting) in zip(eq.bands, bands) {
            band.filterType = setting.0
            band.frequency = setting.1
            band.gain = setting.2
            band.bandwidth = setting.3
            band.bypass = false
        }
        eq.globalGain = 9
        return eq
    }

    /// Apple's dynamics processor set to even out a quiet voice next to a loud one.
    public static func makeCompressor() -> AVAudioUnitEffect {
        let description = AudioComponentDescription(componentType: kAudioUnitType_Effect,
                                                    componentSubType: kAudioUnitSubType_DynamicsProcessor,
                                                    componentManufacturer: kAudioUnitManufacturer_Apple,
                                                    componentFlags: 0, componentFlagsMask: 0)
        let compressor = AVAudioUnitEffect(audioComponentDescription: description)
        let unit = compressor.audioUnit
        AudioUnitSetParameter(unit, kDynamicsProcessorParam_Threshold, kAudioUnitScope_Global, 0, -30, 0)
        AudioUnitSetParameter(unit, kDynamicsProcessorParam_HeadRoom, kAudioUnitScope_Global, 0, 6, 0)
        AudioUnitSetParameter(unit, kDynamicsProcessorParam_AttackTime, kAudioUnitScope_Global, 0, 0.003, 0)
        AudioUnitSetParameter(unit, kDynamicsProcessorParam_ReleaseTime, kAudioUnitScope_Global, 0, 0.15, 0)
        return compressor
    }

    /// Turns the boost on or off without rebuilding the chain: bypassed units pass the
    /// sound through untouched.
    public static func set(_ on: Bool, eq: AVAudioUnitEQ, compressor: AVAudioUnitEffect) {
        eq.bypass = !on
        compressor.bypass = !on
    }
}

/// The disguised-voice copy: the recording with its pitch moved, at its own speed and length,
/// rendered offline. A pitch shift alone does not reliably stop a voice being recognised.
public enum VoiceDisguise {
    public enum DisguiseError: Error, Equatable, LocalizedError {
        case noShift, outOfRange, renderFailed
        public var errorDescription: String? {
            switch self {
            case .noShift: "Choose a shift up or down."
            case .outOfRange: "Choose a shift of up to \(Int(VoiceDisguise.range.upperBound)) semitones."
            case .renderFailed: "The copy could not be rendered."
            }
        }
    }

    /// Semitones either way. Beyond this a voice turns to a cartoon and words smear.
    public static let range: ClosedRange<Double> = -8...8

    /// Writes `source` with its pitch moved by `semitones` to `destination`, in the source's
    /// own sample rate, bit depth and channels; only `fmt ` and `data` chunks, nothing of the
    /// source's metadata. Returns the copy's length.
    @discardableResult
    public static func render(from source: URL, to destination: URL, semitones: Double) throws -> TimeInterval {
        guard semitones != 0 else { throw DisguiseError.noShift }
        guard range.contains(semitones) else { throw DisguiseError.outOfRange }
        let input = try AVAudioFile(forReading: source)
        let format = input.processingFormat
        let total = AVAudioFramePosition(input.length)
        guard total > 0 else { throw AudioEditor.EditError.emptyRange }

        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let pitch = AVAudioUnitTimePitch()
        pitch.pitch = Float(semitones * 100)
        engine.attach(player)
        engine.attach(pitch)
        engine.connect(player, to: pitch, format: format)
        engine.connect(pitch, to: engine.mainMixerNode, format: format)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        try engine.start()
        defer { player.stop(); engine.stop() }
        player.scheduleFile(input, at: nil)
        player.play()

        // AVAudioFile adds its own chunks; the copy goes through AudioEditor afterwards so it
        // holds only the sound, like the trimmed copies.
        let rendered = destination.deletingPathExtension().appendingPathExtension("render.wav")
        defer { try? FileManager.default.removeItem(at: rendered) }
        do {
            let output = try AVAudioFile(forWriting: rendered, settings: input.fileFormat.settings,
                                         commonFormat: .pcmFormatFloat32, interleaved: false)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat,
                                                frameCapacity: engine.manualRenderingMaximumFrameCount) else {
                throw DisguiseError.renderFailed
            }
            // The pitch unit delays its output: skip that much at the start and render that much
            // more at the end, so the copy lines up with the original (and its markers).
            let latency = AVAudioFramePosition((pitch.latency * format.sampleRate).rounded())
            var skip = latency
            while engine.manualRenderingSampleTime < total + latency {
                let left = total + latency - engine.manualRenderingSampleTime
                let frames = AVAudioFrameCount(min(left, AVAudioFramePosition(buffer.frameCapacity)))
                switch try engine.renderOffline(frames, to: buffer) {
                case .success:
                    if skip >= AVAudioFramePosition(buffer.frameLength) {
                        skip -= AVAudioFramePosition(buffer.frameLength)
                        continue
                    }
                    if skip > 0 {
                        try output.write(from: dropping(Int(skip), from: buffer))
                        skip = 0
                    } else {
                        try output.write(from: buffer)
                    }
                case .insufficientDataFromInputNode, .cannotDoInCurrentContext:
                    continue
                case .error:
                    throw DisguiseError.renderFailed
                @unknown default:
                    throw DisguiseError.renderFailed
                }
            }
            output.close()
        }
        return try AudioEditor.copyWAV(from: rendered, to: destination)
    }

    private static func dropping(_ frames: Int, from buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        let kept = Int(buffer.frameLength) - frames
        guard kept > 0, let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: AVAudioFrameCount(kept)),
              let from = buffer.floatChannelData, let to = copy.floatChannelData else { throw DisguiseError.renderFailed }
        for channel in 0..<Int(buffer.format.channelCount) {
            to[channel].update(from: from[channel] + frames, count: kept)
        }
        copy.frameLength = AVAudioFrameCount(kept)
        return copy
    }
}

/// Speech recognition reads one voice channel; a stereo recording is mixed down to a
/// temporary mono file for it. The recording itself is only read.
public enum AudioDownmix {
    /// The number of channels in an audio file, or nil if it can't be read.
    public static func channels(of url: URL) -> Int? {
        (try? AVAudioFile(forReading: url)).map { Int($0.fileFormat.channelCount) }
    }

    /// Writes the average of `source`'s channels to `destination` as 32-bit float mono at the
    /// same sample rate.
    public static func mono(from source: URL, to destination: URL) throws {
        let input = try AVAudioFile(forReading: source)
        let channels = Int(input.processingFormat.channelCount)
        let rate = input.processingFormat.sampleRate
        guard let monoFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let inBuffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 65_536),
              let outBuffer = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: 65_536) else {
            throw AudioEditor.EditError.notPCM
        }
        let output = try AVAudioFile(forWriting: destination, settings: monoFormat.settings,
                                     commonFormat: .pcmFormatFloat32, interleaved: false)
        while input.framePosition < input.length {
            try input.read(into: inBuffer, frameCount: 65_536)
            let frames = Int(inBuffer.frameLength)
            guard frames > 0, let from = inBuffer.floatChannelData, let to = outBuffer.floatChannelData?[0] else { break }
            for i in 0..<frames {
                var sum: Float = 0
                for channel in 0..<channels { sum += from[channel][i] }
                to[i] = sum / Float(channels)
            }
            outBuffer.frameLength = AVAudioFrameCount(frames)
            try output.write(from: outBuffer)
        }
        // Writes are buffered: close now, or a reader that follows may find the end missing.
        output.close()
    }
}

extension ManifestFactory.DerivedMethod {
    public static let pitch = "pitch shifted with AVAudioUnitTimePitch, rendered offline at the original speed and length; source metadata not carried over"
}
