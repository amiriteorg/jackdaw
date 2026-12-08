import Foundation

/// Astronomical solar position and shadow-geometry verification (Jean Meeus / SunCalc).
///
/// Computes solar altitude, compass azimuth (clockwise from True North), expected ground
/// shadow bearing, and shadow length multiplier for any location and UTC timestamp, with
/// zero external dependencies or network requests.
public enum SunCalc {
    public struct SolarPosition: Codable, Hashable, Sendable {
        /// Degrees above the horizon (-90…+90). Negative when the sun is below the horizon.
        public let altitudeDegrees: Double
        /// Compass bearing clockwise from True North (0° = N, 90° = E, 180° = S, 270° = W).
        public let azimuthDegrees: Double

        public init(altitudeDegrees: Double, azimuthDegrees: Double) {
            self.altitudeDegrees = altitudeDegrees
            self.azimuthDegrees = Self.normalizeDegrees(azimuthDegrees)
        }

        /// Compass bearing in which a vertical object casts its ground shadow (opposite the sun).
        public var shadowBearingDegrees: Double {
            Self.normalizeDegrees(azimuthDegrees + 180.0)
        }

        /// Ratio of ground shadow length to vertical object height (`1 / tan(altitude)`),
        /// or nil when the sun is too low (≤ 0.5°) or below the horizon.
        public var shadowLengthRatio: Double? {
            guard altitudeDegrees > 0.5 else { return nil }
            return 1.0 / tan(altitudeDegrees * .pi / 180.0)
        }

        /// Whether any of the sun shows: its upper edge clears the horizon, refraction included
        /// (the standard sunrise and sunset altitude of -0.833°).
        public var isDaylight: Bool { altitudeDegrees > -0.833 }

        public static func normalizeDegrees(_ degrees: Double) -> Double {
            let mod = degrees.truncatingRemainder(dividingBy: 360.0)
            let positive = mod < 0 ? mod + 360.0 : mod
            // A tiny negative angle rounds up to exactly 360 when shifted.
            return positive >= 360 || positive == 0 ? 0 : positive
        }
    }

    public enum ShadowVerification: Equatable, Sendable {
        /// Within `toleranceDegrees` (default ±5°, about as well as a shadow can be measured by
        /// hand) of the expected shadow bearing.
        case match(deltaDegrees: Double, expectedBearing: Double)
        /// Within three times the tolerance: a slope, a leaning object or a rough measurement
        /// can account for it.
        case close(deltaDegrees: Double, expectedBearing: Double)
        /// Further off than that for the claimed time and place.
        case mismatch(deltaDegrees: Double, expectedBearing: Double)
        /// Sun is below the horizon at the claimed time and place.
        case sunBelowHorizon(altitudeDegrees: Double)
        /// The sun is nearly overhead: shadows are short and their direction swings quickly, so
        /// a bearing can't be checked (and the solar azimuth is least accurate there).
        case indeterminate(altitudeDegrees: Double)

        public var summary: String {
            switch self {
            case .match(let delta, _):
                String(format: "Consistent with the sun's position (%.0f° off)", abs(delta))
            case .close(let delta, _):
                String(format: "Roughly consistent with the sun's position (%.0f° off)", abs(delta))
            case .mismatch(let delta, _):
                String(format: "Not consistent with the sun's position (%.0f° off)", abs(delta))
            case .sunBelowHorizon(let alt):
                String(format: "Sun below the horizon (%.1f°)", alt)
            case .indeterminate(let alt):
                String(format: "Sun nearly overhead (%.0f° up): shadow direction can't be checked", alt)
            }
        }
    }

    private static let rad = Double.pi / 180.0
    private static let deg = 180.0 / Double.pi
    private static let obliquity = 23.4397 * (Double.pi / 180.0)
    /// Days between Unix epoch (1970-01-01T00:00:00Z) and J2000.0 (2000-01-01T12:00:00Z).
    private static let j2000UnixDays = 10_957.5

    /// Computes solar altitude and compass azimuth for `(latitude, longitude)` at `date`.
    public static func position(at date: Date, latitude: Double, longitude: Double) -> SolarPosition {
        let d = (date.timeIntervalSince1970 / 86_400.0) - j2000UnixDays

        // Solar mean anomaly and equation of center
        let m = rad * (357.5291 + 0.98560028 * d)
        let c = rad * (1.9148 * sin(m) + 0.02 * sin(2 * m) + 0.0003 * sin(3 * m))
        let p = rad * 102.9372
        let eclipticLongitude = m + c + p + .pi

        // Equatorial coordinates
        let dec = asin(sin(obliquity) * sin(eclipticLongitude))
        let ra = atan2(sin(eclipticLongitude) * cos(obliquity), cos(eclipticLongitude))

        // Local sidereal time & hour angle (east longitude positive)
        let gmst = rad * (280.16 + 360.9856235 * d)
        let hourAngle = gmst + (longitude * rad) - ra

        let phi = latitude * rad
        let sinAlt = sin(phi) * sin(dec) + cos(phi) * cos(dec) * cos(hourAngle)
        let alt = asin(max(-1.0, min(1.0, sinAlt)))

        // Azimuth clockwise from South, then shifted +180° so 0° = True North, 90° = East.
        let y = sin(hourAngle) * cos(dec)
        let x = cos(hourAngle) * sin(phi) * cos(dec) - sin(dec) * cos(phi)
        let azNorth = (atan2(y, x) + .pi) * deg

        return SolarPosition(altitudeDegrees: alt * deg, azimuthDegrees: azNorth)
    }

    /// Shortest signed angular difference `a - b` in `(-180, +180]`.
    public static func angularDifference(_ a: Double, _ b: Double) -> Double {
        var diff = (a - b).truncatingRemainder(dividingBy: 360.0)
        if diff > 180.0 { diff -= 360.0 }
        if diff <= -180.0 { diff += 360.0 }
        return diff
    }

    /// Compares a measured ground shadow compass bearing against the calculated solar shadow
    /// bearing for `(date, latitude, longitude)`.
    public static func verifyShadow(
        measuredBearing: Double,
        at date: Date,
        latitude: Double,
        longitude: Double,
        toleranceDegrees: Double = 5
    ) -> ShadowVerification {
        let sun = position(at: date, latitude: latitude, longitude: longitude)
        guard sun.isDaylight else {
            return .sunBelowHorizon(altitudeDegrees: sun.altitudeDegrees)
        }
        guard sun.altitudeDegrees < 75 else {
            return .indeterminate(altitudeDegrees: sun.altitudeDegrees)
        }
        let expected = sun.shadowBearingDegrees
        let delta = angularDifference(measuredBearing, expected)
        let absDelta = abs(delta)
        if absDelta <= toleranceDegrees {
            return .match(deltaDegrees: delta, expectedBearing: expected)
        } else if absDelta <= toleranceDegrees * 3 {
            return .close(deltaDegrees: delta, expectedBearing: expected)
        } else {
            return .mismatch(deltaDegrees: delta, expectedBearing: expected)
        }
    }

    /// Cardinal / intercardinal compass label ("N", "NE", "E", …) for a compass bearing.
    public static func cardinalLabel(for degrees: Double) -> String {
        let labels = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        let normalized = SolarPosition.normalizeDegrees(degrees)
        let index = Int(((normalized + 22.5) / 45.0).truncatingRemainder(dividingBy: 8.0))
        return labels[max(0, min(labels.count - 1, index))]
    }
}
