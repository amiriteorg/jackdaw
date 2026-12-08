import Foundation

/// Environmental & attitude sensor snapshot taken at the moment of capture.
///
/// Complements GPS coordinates to help detect replay or location spoofing: barometric
/// pressure binds relative elevation, optical attitude (heading/pitch/roll/yaw) binds camera
/// direction for viewshed and solar-shadow checks, and monotonic uptime records local clock
/// progression independently of wall-clock adjustments.
public struct EnvironmentalContext: Codable, Hashable, Sendable {
    /// Device monotonic clock (seconds since boot) at capture time. No longer recorded: it
    /// reveals the boot time, which links captures, and Apple allows it on the device only.
    /// Kept so records from release 1.2 still read.
    public var monotonicUptimeSeconds: Double?
    /// Atmospheric pressure in hectopascals (hPa / mbar) from `CMAltimeter`.
    public var barometricPressureHPa: Double?
    /// Elevation change in meters since the altimeter started. No longer recorded: its zero
    /// is whenever the app happened to start the sensor. Kept for records from release 1.2.
    public var relativeAltitudeMeters: Double?
    /// True-north compass heading in degrees (0…360), as Core Location reports it: the
    /// direction of the top edge of the phone held in portrait.
    public var headingTrueDegrees: Double?
    /// Magnetic-north compass heading in degrees (0…360).
    public var headingMagneticDegrees: Double?
    /// Device pitch in degrees (-90…+90).
    public var pitchDegrees: Double?
    /// Device roll in degrees (-180…+180).
    public var rollDegrees: Double?
    /// Device yaw in degrees (-180…+180).
    public var yawDegrees: Double?
    /// The same attitude as a unit quaternion (w, x, y, z), which has no gimbal lock when the
    /// phone is held upright, unlike pitch, roll and yaw.
    public var attitudeQuaternion: [Double]?
    /// The Core Motion reference frame the attitude is measured against, such as
    /// "xTrueNorthZVertical" (x points to true north, z straight up).
    public var attitudeReferenceFrame: String?
    /// Calculated solar altitude at capture (when location was recorded).
    public var solarAltitudeDegrees: Double?
    /// Calculated solar azimuth clockwise from True North at capture (when location was recorded).
    public var solarAzimuthDegrees: Double?

    public init(
        monotonicUptimeSeconds: Double? = nil,
        barometricPressureHPa: Double? = nil,
        relativeAltitudeMeters: Double? = nil,
        headingTrueDegrees: Double? = nil,
        headingMagneticDegrees: Double? = nil,
        pitchDegrees: Double? = nil,
        rollDegrees: Double? = nil,
        yawDegrees: Double? = nil,
        attitudeQuaternion: [Double]? = nil,
        attitudeReferenceFrame: String? = nil,
        solarAltitudeDegrees: Double? = nil,
        solarAzimuthDegrees: Double? = nil
    ) {
        self.monotonicUptimeSeconds = monotonicUptimeSeconds
        self.barometricPressureHPa = barometricPressureHPa
        self.relativeAltitudeMeters = relativeAltitudeMeters
        self.headingTrueDegrees = headingTrueDegrees
        self.headingMagneticDegrees = headingMagneticDegrees
        self.pitchDegrees = pitchDegrees
        self.rollDegrees = rollDegrees
        self.yawDegrees = yawDegrees
        self.attitudeQuaternion = attitudeQuaternion
        self.attitudeReferenceFrame = attitudeReferenceFrame
        self.solarAltitudeDegrees = solarAltitudeDegrees
        self.solarAzimuthDegrees = solarAzimuthDegrees
    }

    public var isEmpty: Bool {
        monotonicUptimeSeconds == nil
            && barometricPressureHPa == nil
            && relativeAltitudeMeters == nil
            && headingTrueDegrees == nil
            && headingMagneticDegrees == nil
            && pitchDegrees == nil
            && rollDegrees == nil
            && yawDegrees == nil
            && attitudeQuaternion == nil
            && solarAltitudeDegrees == nil
            && solarAzimuthDegrees == nil
    }
}

/// Builds an RFC 8785 canonical JSON environmental provenance sidecar and its SHA-256 digest.
public enum SensorSidecar {
    public static let schemaURI = "https://jackdaw.dev/schema/v1/sensor-sidecar.json"

    public static func dictionary(
        capturedAt: Date,
        location: CaptureLocation?,
        environment: EnvironmentalContext?,
        timestampVerified: Bool? = nil
    ) -> [String: Any] {
        var root: [String: Any] = ["$schema": schemaURI]

        var temporal: [String: Any] = [
            "utc_timestamp": capturedAt.formatted(.iso8601)
        ]
        if let uptime = environment?.monotonicUptimeSeconds {
            temporal["monotonic_uptime_seconds"] = round(uptime, places: 3)
        }
        if let timestampVerified {
            temporal["tsa_assertion_status"] = timestampVerified ? "RFC_3161_VERIFIED" : "UNVERIFIED_OFFLINE"
        }
        root["temporal"] = temporal

        if location != nil || environment?.barometricPressureHPa != nil || environment?.relativeAltitudeMeters != nil {
            var geo: [String: Any] = [:]
            if let location {
                var coords: [String: Any] = [
                    "latitude": round(location.latitude, places: 6),
                    "longitude": round(location.longitude, places: 6)
                ]
                if let altitude = location.altitude {
                    coords["altitude_wgs84_meters"] = round(altitude, places: 2)
                }
                geo["coordinates"] = coords

                var accuracy: [String: Any] = [
                    "horizontal_meters": round(location.horizontalAccuracy, places: 2)
                ]
                if let vAcc = location.verticalAccuracy {
                    accuracy["vertical_meters"] = round(vAcc, places: 2)
                }
                geo["accuracy"] = accuracy

                if let speed = location.speed, speed >= 0 {
                    geo["speed_mps"] = round(speed, places: 2)
                }
                if let course = location.course, course >= 0 {
                    geo["course_degrees"] = round(course, places: 2)
                }
            }
            if let hpa = environment?.barometricPressureHPa {
                geo["barometric_pressure_hpa"] = round(hpa, places: 2)
            }
            if let relAlt = environment?.relativeAltitudeMeters {
                geo["relative_altitude_meters"] = round(relAlt, places: 2)
            }
            root["geospatial"] = geo
        }

        if let env = environment {
            var attitude: [String: Any] = [:]
            if env.headingTrueDegrees != nil || env.headingMagneticDegrees != nil, env.attitudeReferenceFrame != nil {
                attitude["heading_reference"] = "device_top_edge_portrait"
            }
            if let v = env.headingTrueDegrees { attitude["heading_true_north_degrees"] = round(v, places: 2) }
            if let v = env.headingMagneticDegrees { attitude["heading_magnetic_north_degrees"] = round(v, places: 2) }
            if let v = env.pitchDegrees { attitude["pitch_degrees"] = round(v, places: 2) }
            if let v = env.rollDegrees { attitude["roll_degrees"] = round(v, places: 2) }
            if let v = env.yawDegrees { attitude["yaw_degrees"] = round(v, places: 2) }
            if let q = env.attitudeQuaternion, q.count == 4 { attitude["quaternion_wxyz"] = q.map { round($0, places: 6) } }
            if let frame = env.attitudeReferenceFrame { attitude["reference_frame"] = frame }
            if !attitude.isEmpty { root["optical_attitude"] = attitude }

            var solar: [String: Any] = [:]
            if let alt = env.solarAltitudeDegrees { solar["altitude_degrees"] = round(alt, places: 2) }
            if let az = env.solarAzimuthDegrees {
                solar["azimuth_degrees"] = round(az, places: 2)
                solar["expected_shadow_bearing_degrees"] = round(SunCalc.SolarPosition.normalizeDegrees(az + 180.0), places: 2)
            }
            if !solar.isEmpty { root["solar_reference"] = solar }
        }

        // A sensor can report NaN; leave such a reading out rather than fail the capture.
        return CanonicalJSON.droppingNonFiniteNumbers(root) as? [String: Any] ?? root
    }

    public static func canonicalData(
        capturedAt: Date,
        location: CaptureLocation?,
        environment: EnvironmentalContext?,
        timestampVerified: Bool? = nil
    ) throws -> Data {
        try CanonicalJSON.encode(dictionary(
            capturedAt: capturedAt,
            location: location,
            environment: environment,
            timestampVerified: timestampVerified
        ))
    }

    public static func sha256Hex(
        capturedAt: Date,
        location: CaptureLocation?,
        environment: EnvironmentalContext?,
        timestampVerified: Bool? = nil
    ) throws -> String {
        Hashing.sha256Hex(of: try canonicalData(
            capturedAt: capturedAt,
            location: location,
            environment: environment,
            timestampVerified: timestampVerified
        ))
    }

    private static func round(_ value: Double, places: Int) -> Double {
        let factor = pow(10.0, Double(places))
        return (value * factor).rounded() / factor
    }
}
