import Foundation

/// The A-weighting curve of IEC 61672-1 (and ANSI S1.42), as a digital filter.
///
/// The analog prototype is the standard's pole-zero design: four zeros at 0 Hz, a double
/// pole at 20.6 Hz, single poles at 107.7 Hz and 737.9 Hz and a double pole at 12.2 kHz.
/// It is mapped to the sample rate with the bilinear transform, without pre-warping:
/// at 48 kHz that leaves the curve within a fraction of a decibel up to 4 kHz and about
/// 1.2 dB low at 10 kHz, inside the class 1 tolerance there (+2.0/-3.0 dB). The filter
/// is normalised to 0 dB at 1 kHz, as the standard's curve is.
///
/// It runs as three biquads in Double, which keeps the low double pole (very close to
/// z = 1 at 48 kHz) stable.
public struct AWeightingFilter: Sendable {
    /// The standard's pole frequencies, in Hz (IEC 61672-1, annex E).
    public static let f1 = 20.598_997
    public static let f2 = 107.652_65
    public static let f3 = 737.862_23
    public static let f4 = 12_194.217

    public let sampleRate: Double
    private var sections: [Biquad]
    private let gain: Double

    public init(sampleRate: Double = 48_000) {
        self.sampleRate = sampleRate
        let k = 2 * sampleRate
        // Bilinear transform of an analog pole at -2πf: z = (K - 2πf) / (K + 2πf).
        func pole(_ f: Double) -> Double {
            let w = 2 * Double.pi * f
            return (k - w) / (k + w)
        }
        let p1 = pole(Self.f1), p2 = pole(Self.f2), p3 = pole(Self.f3), p4 = pole(Self.f4)
        // The four zeros at s = 0 map to z = 1; the two poles in excess of the zeros put two
        // zeros at Nyquist, z = -1.
        sections = [
            Biquad(zeros: (1, 1), poles: (p1, p1)),
            Biquad(zeros: (1, 1), poles: (p2, p3)),
            Biquad(zeros: (-1, -1), poles: (p4, p4))
        ]
        let unscaled = sections.reduce(1.0) { $0 * $1.magnitude(at: 1000, sampleRate: sampleRate) }
        gain = 1 / unscaled
    }

    /// Filters one sample.
    public mutating func process(_ x: Double) -> Double {
        var y = x * gain
        for i in sections.indices { y = sections[i].process(y) }
        return y
    }

    /// Filters `samples` in place.
    public mutating func process(_ samples: inout [Double]) {
        for i in samples.indices { samples[i] = process(samples[i]) }
    }

    /// The digital filter's gain at `frequency`, in dB.
    public func response(at frequency: Double) -> Double {
        let magnitude = sections.reduce(gain) { $0 * $1.magnitude(at: frequency, sampleRate: sampleRate) }
        return 20 * log10(magnitude)
    }

    /// The standard's A-weighting at `frequency`, in dB: the analog curve the filter follows.
    public static func nominal(at frequency: Double) -> Double {
        let f2 = frequency * frequency
        let numerator = pow(f4, 2) * f2 * f2
        let denominator = (f2 + pow(f1, 2)) * sqrt((f2 + pow(Self.f2, 2)) * (f2 + pow(f3, 2))) * (f2 + pow(f4, 2))
        // +2.00 dB brings the curve to 0 dB at 1 kHz (the standard's A1000 normalisation).
        return 20 * log10(numerator / denominator) + 2.0
    }

    /// One second-order section, direct form II transposed.
    struct Biquad: Sendable {
        let b0, b1, b2, a1, a2: Double
        var s1 = 0.0, s2 = 0.0

        init(zeros: (Double, Double), poles: (Double, Double)) {
            b0 = 1
            b1 = -(zeros.0 + zeros.1)
            b2 = zeros.0 * zeros.1
            a1 = -(poles.0 + poles.1)
            a2 = poles.0 * poles.1
        }

        mutating func process(_ x: Double) -> Double {
            let y = b0 * x + s1
            s1 = b1 * x - a1 * y + s2
            s2 = b2 * x - a2 * y
            return y
        }

        func magnitude(at frequency: Double, sampleRate: Double) -> Double {
            let w = 2 * Double.pi * frequency / sampleRate
            // H(e^jw) = (b0 + b1 e^-jw + b2 e^-2jw) / (1 + a1 e^-jw + a2 e^-2jw)
            let numRe = b0 + b1 * cos(w) + b2 * cos(2 * w)
            let numIm = -(b1 * sin(w) + b2 * sin(2 * w))
            let denRe = 1 + a1 * cos(w) + a2 * cos(2 * w)
            let denIm = -(a1 * sin(w) + a2 * sin(2 * w))
            return sqrt((numRe * numRe + numIm * numIm) / (denRe * denRe + denIm * denIm))
        }
    }
}
