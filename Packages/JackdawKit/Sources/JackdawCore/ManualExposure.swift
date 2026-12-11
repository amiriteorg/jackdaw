import Foundation

/// The values a photographer dials in: shutter speeds and ISO in the usual third stops,
/// white balance in Kelvin, and the labels a camera shows for them.
public enum ManualExposure {
    /// Shutter speeds in seconds, fastest first: whole and third stops from 1/8000 s to 1 s.
    public static let shutterSpeeds: [Double] = [
        1.0 / 8000, 1.0 / 6400, 1.0 / 5000, 1.0 / 4000, 1.0 / 3200, 1.0 / 2500, 1.0 / 2000, 1.0 / 1600,
        1.0 / 1250, 1.0 / 1000, 1.0 / 800, 1.0 / 640, 1.0 / 500, 1.0 / 400, 1.0 / 320, 1.0 / 250,
        1.0 / 200, 1.0 / 160, 1.0 / 125, 1.0 / 100, 1.0 / 80, 1.0 / 60, 1.0 / 50, 1.0 / 40, 1.0 / 30,
        1.0 / 25, 1.0 / 20, 1.0 / 15, 1.0 / 13, 1.0 / 10, 1.0 / 8, 1.0 / 6, 1.0 / 5, 1.0 / 4, 0.3,
        0.4, 0.5, 0.6, 0.8, 1
    ]

    /// ISO values in third stops, 25 to 12800.
    public static let isoValues: [Double] = [
        25, 32, 40, 50, 64, 80, 100, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1000, 1250, 1600,
        2000, 2500, 3200, 4000, 5000, 6400, 8000, 10000, 12800
    ]

    /// White balance in Kelvin, 2500 to 8000 in steps of 100.
    public static let kelvinValues: [Double] = stride(from: 2500.0, through: 8000.0, by: 100.0).map { $0 }

    /// The values of `scale` a device can use, given its range; the range's own ends are
    /// added when the scale doesn't reach them, so every setting the device has is reachable.
    public static func values(_ scale: [Double], within range: ClosedRange<Double>) -> [Double] {
        var inside = scale.filter { range.contains($0) }
        if inside.first.map({ $0 > range.lowerBound * 1.01 }) ?? true { inside.insert(range.lowerBound, at: 0) }
        if inside.last.map({ $0 < range.upperBound * 0.99 }) ?? true { inside.append(range.upperBound) }
        return inside
    }

    /// The index of the value in `values` nearest to `value`, judged in stops (ratios).
    public static func nearest(_ value: Double, in values: [Double]) -> Int {
        guard value > 0, !values.isEmpty else { return 0 }
        return values.indices.min { abs(log2(values[$0] / value)) < abs(log2(values[$1] / value)) } ?? 0
    }

    /// "1/250", "1/4", "0.5\"", "1\"": fractions below 0.3 s, seconds from there, as on a dial.
    public static func shutterLabel(_ seconds: Double) -> String {
        guard seconds > 0 else { return "–" }
        if seconds >= 0.3 {
            let rounded = (seconds * 10).rounded() / 10
            return rounded == rounded.rounded() ? "\(Int(rounded))\"" : String(format: "%.1f\"", rounded)
        }
        return "1/\(Int((1 / seconds).rounded()))"
    }

    public static func isoLabel(_ iso: Double) -> String { "\(Int(iso.rounded()))" }

    public static func kelvinLabel(_ kelvin: Double) -> String { "\(Int(kelvin.rounded()))K" }

    /// The exposure time at `toISO` that matches `duration` at `fromISO`, so changing one of
    /// the two keeps the picture as bright as it was. Clamped to what the device can do.
    public static func equivalentDuration(_ duration: Double, fromISO: Double, toISO: Double,
                                          within range: ClosedRange<Double>) -> Double {
        guard fromISO > 0, toISO > 0 else { return duration }
        return min(max(duration * fromISO / toISO, range.lowerBound), range.upperBound)
    }

    /// The ISO at `toDuration` that matches `iso` at `fromDuration`, clamped to the device.
    public static func equivalentISO(_ iso: Double, fromDuration: Double, toDuration: Double,
                                     within range: ClosedRange<Double>) -> Double {
        guard fromDuration > 0, toDuration > 0 else { return iso }
        return min(max(iso * fromDuration / toDuration, range.lowerBound), range.upperBound)
    }
}

extension ManualExposure {
    /// The exposure to apply when the photographer has set a shutter speed, an ISO, or both.
    /// With one set, the other follows from `metered` (the camera's own exposure when manual
    /// began), so the picture stays as bright as it was while the dial turns: shutter or ISO
    /// priority, as on a camera. Nil when neither is set (automatic exposure).
    /// `bias` (in stops) brightens or darkens through the value that follows, as exposure
    /// compensation does in a priority mode; with both set by hand there is none to move.
    public static func resolve(shutter: Double?, iso: Double?, metered: (duration: Double, iso: Double),
                               durations: ClosedRange<Double>, isos: ClosedRange<Double>,
                               bias: Double = 0) -> (duration: Double, iso: Double)? {
        let gain = pow(2, bias)
        switch (shutter, iso) {
        case (nil, nil):
            return nil
        case let (shutter?, iso?):
            return (min(max(shutter, durations.lowerBound), durations.upperBound), min(max(iso, isos.lowerBound), isos.upperBound))
        case let (shutter?, nil):
            let d = min(max(shutter, durations.lowerBound), durations.upperBound)
            return (d, equivalentISO(metered.iso * gain, fromDuration: metered.duration, toDuration: d, within: isos))
        case let (nil, iso?):
            let i = min(max(iso, isos.lowerBound), isos.upperBound)
            return (equivalentDuration(metered.duration * gain, fromISO: metered.iso, toISO: i, within: durations), i)
        }
    }
}

/// The 35 mm-equivalent focal length of a lens, from its horizontal field of view: the
/// figure photographers compare lenses by ("24 mm", "77 mm").
public enum FocalLength {
    public static func equivalent(horizontalFieldOfView degrees: Double, zoom: Double = 1) -> Double {
        guard degrees > 0, degrees < 180, zoom > 0 else { return 0 }
        return 36 / (2 * tan(degrees * .pi / 360)) * zoom
    }

    public static func label(_ millimetres: Double) -> String {
        millimetres > 0 ? "\(Int(millimetres.rounded())) mm" : ""
    }
}
