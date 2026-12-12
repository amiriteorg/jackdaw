import Foundation

/// Sound levels in decibels from microphone samples: the arithmetic of a sound level meter.
///
/// A phone microphone is not calibrated, so the reference is a nominal assumption: a
/// full-scale sine reads `nominalFullScale` dB. The person can add a calibration offset
/// measured against a real meter. Every figure built on this is approximate and is
/// labelled so wherever it is shown or saved.
public enum SoundLevel {
    /// What a full-scale sine (RMS 0.707) reads before calibration, in dB. Typical MEMS
    /// phone microphones put 94 dB SPL near -26 dBFS, which puts full scale near 120 dB.
    public static let nominalFullScale = 120.0
    /// Below this the result is reported as this floor, not minus infinity.
    public static let floor = 0.0

    /// The level of a mean square (of samples in -1...1), in dB, with `offset` added on top of
    /// the nominal reference (the calibration offset).
    public static func decibels(meanSquare: Double, offset: Double = 0) -> Double {
        guard meanSquare > 0, meanSquare.isFinite else { return floor }
        // A full-scale sine has a mean square of 1/2: double it so it reads 0 dB re full scale.
        return max(floor, 10 * log10(2 * meanSquare) + nominalFullScale + offset)
    }

    /// The equivalent continuous level of levels taken over equal spans: the energy average,
    /// not the arithmetic mean. Nil for no levels.
    public static func leq(_ levels: [Double]) -> Double? {
        guard !levels.isEmpty else { return nil }
        let energy = levels.reduce(0.0) { $0 + pow(10, $1 / 10) } / Double(levels.count)
        return 10 * log10(energy)
    }

    /// The highest level. Nil for no levels.
    public static func lmax(_ levels: [Double]) -> Double? { levels.max() }
}

/// Exponential time weighting of a squared signal: Fast (125 ms) or Slow (1 s), as a sound
/// level meter's needle moves.
public struct TimeWeighting: Sendable {
    public static let fast = 0.125
    public static let slow = 1.0

    private let alpha: Double
    public private(set) var meanSquare = 0.0

    public init(timeConstant: Double = TimeWeighting.fast, sampleRate: Double) {
        alpha = 1 - exp(-1 / (timeConstant * sampleRate))
    }

    public mutating func process(squared x2: Double) {
        meanSquare += alpha * (x2 - meanSquare)
    }
}

/// One second of a noise log: its equivalent level and the highest Fast-weighted level in it.
public struct NoiseReading: Codable, Hashable, Sendable {
    /// Whole seconds from the start of the log to the start of this second.
    public var second: Int
    /// LAeq over the second, dB.
    public var leq: Double
    /// LAFmax within the second, dB.
    public var lmax: Double

    public init(second: Int, leq: Double, lmax: Double) {
        self.second = second
        self.leq = leq
        self.lmax = lmax
    }
}

/// A-weighted sound level meter: feed it samples, read the live Fast level and collect one
/// reading per second.
public struct LevelMeter: Sendable {
    public let sampleRate: Double
    /// Added to the nominal reference: the calibration offset, in dB.
    public var offset: Double
    private var filter: AWeightingFilter
    private var fast: TimeWeighting
    private let samplesPerSecond: Int
    private var sum = 0.0
    private var count = 0
    private var maxFast = 0.0
    private var seconds = 0

    public init(sampleRate: Double, offset: Double = 0) {
        self.sampleRate = sampleRate
        self.offset = offset
        filter = AWeightingFilter(sampleRate: sampleRate)
        fast = TimeWeighting(timeConstant: TimeWeighting.fast, sampleRate: sampleRate)
        samplesPerSecond = max(1, Int(sampleRate.rounded()))
    }

    /// The A-weighted, Fast time-weighted level now (LAF), dB.
    public var level: Double { SoundLevel.decibels(meanSquare: fast.meanSquare, offset: offset) }

    /// Seconds completed so far.
    public var elapsedSeconds: Int { seconds }

    /// Filters and measures `samples`; returns the seconds completed in them.
    public mutating func process(_ samples: UnsafeBufferPointer<Float>) -> [NoiseReading] {
        var done: [NoiseReading] = []
        for sample in samples {
            let y = filter.process(Double(sample))
            let y2 = y * y
            fast.process(squared: y2)
            sum += y2
            maxFast = max(maxFast, fast.meanSquare)
            count += 1
            if count == samplesPerSecond {
                done.append(NoiseReading(second: seconds,
                                         leq: SoundLevel.decibels(meanSquare: sum / Double(count), offset: offset),
                                         lmax: SoundLevel.decibels(meanSquare: maxFast, offset: offset)))
                seconds += 1
                sum = 0
                count = 0
                maxFast = 0
            }
        }
        return done
    }

    /// As `process(_:)` for an array (tests, offline use).
    public mutating func process(_ samples: [Float]) -> [NoiseReading] {
        samples.withUnsafeBufferPointer { process($0) }
    }
}
