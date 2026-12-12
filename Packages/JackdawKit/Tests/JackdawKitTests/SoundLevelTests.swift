import Foundation
import Testing
@testable import JackdawCore

@Suite("Sound level meter: A-weighting, Leq, Lmax and clip triggers")
struct SoundLevelTests {
    /// A sine of `frequency` Hz at `amplitude`, `seconds` long, at `rate`.
    static func sine(_ frequency: Double, seconds: Double, amplitude: Double = 0.5, rate: Double = 48_000) -> [Double] {
        (0..<Int(seconds * rate)).map { amplitude * sin(2 * .pi * frequency * Double($0) / rate) }
    }

    static func rms(_ x: ArraySlice<Double>) -> Double {
        sqrt(x.reduce(0) { $0 + $1 * $1 } / Double(x.count))
    }

    /// The filter's measured gain on a synthetic sine, in dB, after it has settled.
    static func measuredGain(_ frequency: Double, rate: Double = 48_000) -> Double {
        var filter = AWeightingFilter(sampleRate: rate)
        let input = sine(frequency, seconds: 2, rate: rate)
        var output = input
        filter.process(&output)
        let settled = Int(rate)  // drop the first second: the 20.6 Hz double pole settles in ~50 ms
        return 20 * log10(rms(output[settled...]) / rms(input[settled...]))
    }

    /// IEC 61672-1 class 1: nominal A-weighting and acceptance limits (dB) at the test
    /// frequencies. 10 kHz uses the 2002 edition's +2.0/-3.0, tighter than 2013's +2.6/-3.6.
    /// The standard's nominal frequencies stand for exact base-ten ones, 1 kHz × 10^(n/10)
    /// ("31.5 Hz" is 31.62 Hz, "4 kHz" is 3981 Hz), and its table is computed at those.
    static let table: [(frequency: Double, nominal: Double, plus: Double, minus: Double)] = [
        (exact(-15), -39.4, 1.5, 1.5),  // 31.5 Hz
        (exact(-10), -19.1, 1.0, 1.0),  // 100 Hz
        (exact(0), 0.0, 0.7, 0.7),      // 1 kHz
        (exact(6), 1.0, 1.0, 1.0),      // 4 kHz
        (exact(10), -2.5, 2.0, 3.0)     // 10 kHz
    ]

    static func exact(_ band: Int) -> Double { 1000 * pow(10, Double(band) / 10) }

    @Test("The filter meets the class 1 tolerances on synthetic sines at 48 kHz",
          arguments: SoundLevelTests.table.map(\.frequency))
    func toleranceTable(frequency: Double) {
        let row = Self.table.first { $0.frequency == frequency }!
        let gain = Self.measuredGain(frequency)
        #expect(gain <= row.nominal + row.plus, "\(frequency) Hz: \(gain) dB")
        #expect(gain >= row.nominal - row.minus, "\(frequency) Hz: \(gain) dB")
    }

    @Test("The standard's formula gives the table's nominal values")
    func nominalCurve() {
        for row in Self.table {
            #expect(abs(AWeightingFilter.nominal(at: row.frequency) - row.nominal) < 0.05, "\(row.frequency) Hz")
        }
    }

    @Test("Up to 4 kHz the digital filter follows the analog curve within 0.15 dB; 1 kHz is 0 dB")
    func followsAnalogCurve() {
        let filter = AWeightingFilter(sampleRate: 48_000)
        for frequency in [20.0, 31.5, 63, 100, 250, 500, 1000, 2000, 4000] {
            #expect(abs(filter.response(at: frequency) - AWeightingFilter.nominal(at: frequency)) < 0.15, "\(frequency) Hz")
        }
        #expect(abs(filter.response(at: 1000)) < 0.001)
        #expect(abs(Self.measuredGain(1000)) < 0.05)
    }

    @Test("The measured gain agrees with the filter's computed response")
    func measuredMatchesComputed() {
        let filter = AWeightingFilter(sampleRate: 48_000)
        for frequency in [31.5, 100, 4000, 10_000] {
            #expect(abs(Self.measuredGain(frequency) - filter.response(at: frequency)) < 0.05, "\(frequency) Hz")
        }
    }

    @Test("Designed for another sample rate, 1 kHz still passes at 0 dB")
    func otherSampleRate() {
        #expect(abs(Self.measuredGain(1000, rate: 44_100)) < 0.05)
        #expect(abs(Self.measuredGain(100, rate: 44_100) - -19.1) < 1.0)
    }

    @Test("Leq is the energy average and Lmax the highest")
    func leqAndLmax() {
        #expect(SoundLevel.leq([]) == nil)
        #expect(SoundLevel.lmax([]) == nil)
        #expect(abs(SoundLevel.leq([60, 60, 60])! - 60) < 1e-9)
        // One second at 80 dB among nine at 50 dB: dominated by the loud second, not 53 dB.
        let leq = SoundLevel.leq([80] + Array(repeating: 50, count: 9))!
        #expect(abs(leq - 70.0) < 0.05)
        // A near-silent second beside a 60 dB one halves the energy: 3 dB down.
        #expect(abs(SoundLevel.leq([60, 0])! - 57.0) < 0.02)
        #expect(SoundLevel.lmax([42, 81.5, 60]) == 81.5)
    }

    @Test("Decibels: a full-scale sine reads the nominal reference, silence the floor, offset adds")
    func decibels() {
        #expect(abs(SoundLevel.decibels(meanSquare: 0.5) - SoundLevel.nominalFullScale) < 1e-9)
        #expect(abs(SoundLevel.decibels(meanSquare: 0.5, offset: -3.5) - (SoundLevel.nominalFullScale - 3.5)) < 1e-9)
        #expect(SoundLevel.decibels(meanSquare: 0) == SoundLevel.floor)
        #expect(SoundLevel.decibels(meanSquare: .nan) == SoundLevel.floor)
        // 20 dB down in amplitude is 20 dB down in level.
        #expect(abs(SoundLevel.decibels(meanSquare: 0.005) - (SoundLevel.nominalFullScale - 20)) < 1e-9)
    }

    @Test("The meter gives one reading per second: Leq of a steady tone, Lmax of a burst")
    func meterReadings() {
        var meter = LevelMeter(sampleRate: 48_000, offset: 2)
        // 1 kHz (0 dB A-weighting) at half scale: 120 - 6.02 + 2 = 115.98 dB.
        let tone = Self.sine(1000, seconds: 3, amplitude: 0.5).map(Float.init)
        let readings = meter.process(tone)
        #expect(readings.map(\.second) == [0, 1, 2])
        let expected = SoundLevel.nominalFullScale + 20 * log10(0.5) + 2
        for reading in readings.dropFirst() {
            #expect(abs(reading.leq - expected) < 0.05)
            // A steady tone's Fast level sits at its Leq.
            #expect(abs(reading.lmax - expected) < 0.2)
        }
        #expect(abs(meter.level - expected) < 0.2)

        // A quiet second with a 200 ms burst 30 dB louder: Lmax rises far above that second's Leq.
        var burstMeter = LevelMeter(sampleRate: 48_000)
        var quiet = Self.sine(1000, seconds: 1, amplitude: 0.01)
        let loud = Self.sine(1000, seconds: 0.2, amplitude: 0.01 * pow(10, 1.5))
        quiet.replaceSubrange(0..<loud.count, with: loud)
        let burst = burstMeter.process(quiet.map(Float.init))
        #expect(burst.count == 1)
        #expect(burst[0].lmax > burst[0].leq + 5)
        #expect(burstMeter.elapsedSeconds == 1)
    }

    @Test("A low rumble reads far lower A-weighted than a 1 kHz tone of the same amplitude")
    func weightingApplied() {
        var low = LevelMeter(sampleRate: 48_000)
        var mid = LevelMeter(sampleRate: 48_000)
        let lowReadings = low.process(Self.sine(31.5, seconds: 2, amplitude: 0.5).map(Float.init))
        let midReadings = mid.process(Self.sine(1000, seconds: 2, amplitude: 0.5).map(Float.init))
        let difference = midReadings[1].leq - lowReadings[1].leq
        #expect(abs(difference - 39.4) < 1.5)
    }

    @Test("A clip starts after the level holds above the threshold for N seconds")
    func triggerStarts() {
        var trigger = NoiseTrigger(threshold: 60, holdSeconds: 3, releaseSeconds: 2, maxClipSeconds: 100)
        // A brief loud spell resets when it drops.
        #expect([61, 62, 50, 61, 61].compactMap { trigger.feed($0) }.isEmpty)
        #expect(trigger.feed(60) == .start(loudFor: 3))  // the threshold itself counts as loud
        #expect(trigger.isClipping)
        // Stays on through one quiet second, ends after two in a row.
        #expect(trigger.feed(55) == nil)
        #expect(trigger.feed(70) == nil)
        #expect(trigger.feed(55) == nil)
        #expect(trigger.feed(55) == .stop)
        #expect(!trigger.isClipping)
        // Ending resets the count: a new clip needs another N loud seconds.
        #expect(trigger.feed(70) == nil)
        #expect(trigger.feed(70) == nil)
        #expect(trigger.feed(70) == .start(loudFor: 3))
    }

    @Test("A clip ends at its longest even while it stays loud, and the next needs N seconds again")
    func triggerMaxLength() {
        var trigger = NoiseTrigger(threshold: 60, holdSeconds: 1, releaseSeconds: 5, maxClipSeconds: 4)
        #expect(trigger.feed(80) == .start(loudFor: 1))
        let events = (0..<4).map { _ in trigger.feed(80) }
        #expect(events == [nil, nil, nil, .stop])
        #expect(trigger.feed(80) == .start(loudFor: 1))
    }

    @Test("Hold and release are at least a second")
    func triggerBounds() {
        let trigger = NoiseTrigger(threshold: 60, holdSeconds: 0, releaseSeconds: -2, maxClipSeconds: 0)
        #expect(trigger.holdSeconds == 1)
        #expect(trigger.releaseSeconds == 1)
        #expect(trigger.maxClipSeconds == 1)
    }
}
