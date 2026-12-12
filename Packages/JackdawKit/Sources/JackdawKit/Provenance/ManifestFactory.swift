import Foundation

/// What the app knows about a capture at the moment it is signed.
public struct CaptureContext: Codable, Sendable, Hashable {
    public var capturedAt: Date
    public var location: CaptureLocation?
    public var deviceModel: String
    public var systemVersion: String
    public var appVersion: String
    public var duration: TimeInterval?
    /// How the capture pipeline was set up (e.g. "Bayer RAW, no processing"), recorded
    /// in the manifest so a reader knows what kind of data they are looking at.
    public var captureSettings: [String: String]
    /// Seconds into a recording where the operator dropped a marker (an interview
    /// question, an incident). Optional so queued captures from older builds still decode.
    public var markers: [TimeInterval]?
    /// Optional environmental and optical-attitude sensor snapshot taken at capture.
    public var environment: EnvironmentalContext?
    /// Optional 5-second raw PCM SHA-256 chunk hashes for WAV audio captures.
    public var audioChunkHashes: [String]?
    /// The library folder to file the capture under. Kept in the library only: folder
    /// names are private and never go into the signed manifest.
    public var folder: String?
    /// SHA-256 of each 2-second span of a video's samples (`MovieSegments`); set at signing.
    public var videoSegmentHashes: [String]?
    /// Names given to markers while recording, by index. Kept in the library only, like the
    /// folder: never signed.
    public var markerNames: [String]? = nil
    /// The transcript made live while recording, on the device. Kept in the library only;
    /// the ingestor binds it to the signed file's hash.
    public var transcript: Transcript? = nil
    /// The title to give the capture in the library (a walkthrough step's name), instead of
    /// the kind and time. Library only, like the folder: the signed title stays generic.
    public var libraryTitle: String?
    /// The walkthrough step the capture is for. Library only.
    public var walkthroughStep: UUID?

    public init(
        capturedAt: Date,
        location: CaptureLocation? = nil,
        deviceModel: String,
        systemVersion: String,
        appVersion: String,
        duration: TimeInterval? = nil,
        captureSettings: [String: String] = [:],
        markers: [TimeInterval]? = nil,
        environment: EnvironmentalContext? = nil,
        audioChunkHashes: [String]? = nil
    ) {
        self.capturedAt = capturedAt
        self.location = location
        self.deviceModel = deviceModel
        self.systemVersion = systemVersion
        self.appVersion = appVersion
        self.duration = duration
        self.captureSettings = captureSettings
        self.markers = markers
        self.environment = environment
        self.audioChunkHashes = audioChunkHashes
    }
}

/// Builds the C2PA manifest definition for a fresh capture.
///
/// Built as a dictionary and serialised with JSONSerialization so no user-supplied
/// value (a title, say) can break out of a string and inject manifest fields.
public enum ManifestFactory {
    public static let captureAssertionLabel = "org.amirite.jackdaw.capture"
    public static let sensorsAssertionLabel = "org.amirite.jackdaw.sensors"
    public static let videoSegmentsAssertionLabel = "org.amirite.jackdaw.video-segments"
    static let digitalCapture = "http://cv.iptc.org/newscodes/digitalsourcetype/digitalCapture"
    /// A log the app drew from measurements (the noise log) is data-driven media, not a capture
    /// of the scene.
    static let dataDrivenMedia = "http://cv.iptc.org/newscodes/digitalsourcetype/dataDrivenMedia"

    public static func manifestJSON(kind: EvidenceItem.Kind, format: MediaFormat, title: String, context: CaptureContext,
                                    sequence: SequenceLink? = nil) throws -> String {
        let when = context.capturedAt.formatted(.iso8601)

        var capture: [String: Any] = [
            "kind": kind.rawValue,
            "captured_at": when,
            "device_model": context.deviceModel,
            "system_version": context.systemVersion,
            "location_recorded": context.location != nil
        ]
        if !context.captureSettings.isEmpty {
            capture["capture_settings"] = context.captureSettings
        }
        if let markers = context.markers, !markers.isEmpty {
            capture["markers_seconds"] = markers.map { ($0 * 1000).rounded() / 1000 }
        }
        if let sequence {
            capture["sequence"] = sequence.number
            capture["previous_sha256"] = sequence.previousSHA256 ?? "none (first in sequence)"
        }
        if let duration = context.duration {
            capture["duration_seconds"] = duration
        }
        if let location = context.location {
            var loc: [String: Any] = [
                "latitude": location.latitude,
                "longitude": location.longitude,
                "horizontal_accuracy_m": location.horizontalAccuracy,
                "fixed_at": location.timestamp.formatted(.iso8601)
            ]
            if let altitude = location.altitude { loc["altitude_m"] = altitude }
            if let vAcc = location.verticalAccuracy { loc["vertical_accuracy_m"] = vAcc }
            if let speed = location.speed, speed >= 0 { loc["speed_mps"] = speed }
            if let course = location.course, course >= 0 { loc["course_degrees"] = course }
            capture["location"] = loc
        }
        if let chunkHashes = context.audioChunkHashes, !chunkHashes.isEmpty {
            capture["audio_chunk_seconds"] = AcousticIntegrity.defaultChunkSeconds
            capture["audio_chunk_sha256_5s"] = chunkHashes
        }

        var assertions: [[String: Any]] = [
            [
                "label": "c2pa.actions",
                "data": [
                    "actions": [[
                        "action": "c2pa.created",
                        "digitalSourceType": kind == .log ? dataDrivenMedia : digitalCapture,
                        "when": when
                    ]]
                ]
            ]
        ]

        if let env = context.environment, !env.isEmpty {
            let sidecarDict = SensorSidecar.dictionary(
                capturedAt: context.capturedAt,
                location: context.location,
                environment: env
            )
            if let digest = try? CanonicalJSON.sha256Hex(of: sidecarDict) {
                capture["sensor_sidecar_sha256"] = digest
                capture["sensor_sidecar_canonicalization"] = "RFC8785"
            }
            assertions.append([
                "label": sensorsAssertionLabel,
                "data": sidecarDict
            ])
        }

        // Its own assertion, with the rule spelled out, so the list can be checked without
        // this app (the audio hashes came first and stay in the capture assertion).
        if let segments = context.videoSegmentHashes, !segments.isEmpty {
            assertions.append([
                "label": videoSegmentsAssertionLabel,
                "data": [
                    "segment_seconds": MovieSegments.defaultSegmentSeconds,
                    "scheme": MovieSegments.scheme,
                    "sha256": segments
                ] as [String: Any]
            ])
        }

        assertions.append([
            "label": captureAssertionLabel,
            "data": capture
        ])

        let manifest: [String: Any] = [
            "claim_generator_info": [["name": "Jackdaw", "version": context.appVersion]],
            "title": title,
            "format": format.mimeType,
            "assertions": assertions
        ]
        let finite = CanonicalJSON.droppingNonFiniteNumbers(manifest) ?? manifest
        let data = try JSONSerialization.data(withJSONObject: finite, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    public static let derivedAssertionLabel = "org.amirite.jackdaw.derived"

    /// How a copy was made, as its manifest says.
    public enum DerivedMethod {
        public static let cover = "opaque fill; source metadata not carried over"
        public static let clean = "re-encoded image; source metadata not carried over"
        public static let audio = "PCM samples copied (muted stretches zeroed); source metadata not carried over"
        public static let video = "streams copied without re-encoding; source metadata not carried over"
    }

    /// The manifest for a copy made from a signed capture, such as one with areas covered.
    ///
    /// It deliberately does not include the source as an ingredient: an ingredient carries the
    /// source's whole manifest store (location, device, its thumbnail), which would undo the
    /// point of covering anything. The source is named by SHA-256 only, so whoever holds the
    /// original can prove the link and nobody else learns anything from it.
    ///
    /// `method` says how the copy was made; `details` adds what the edit was (a trimmed stretch,
    /// muted stretches), to both the edit action and the derived assertion.
    public static func derivedManifestJSON(format: MediaFormat, title: String, appVersion: String, createdAt: Date,
                                           source: DerivedSource, regions: Int,
                                           method: String = DerivedMethod.cover, details: [String: String] = [:]) throws -> String {
        let when = createdAt.formatted(.iso8601)
        var parameters: [String: Any] = ["regions_covered": regions]
        var derived: [String: Any] = [
            "source_sha256": source.sourceSHA256,
            "edit": source.edit,
            "regions_covered": regions,
            "method": method,
            "created_at": when
        ]
        for (key, value) in details { parameters[key] = value; derived[key] = value }
        let manifest: [String: Any] = [
            "claim_generator_info": [["name": "Jackdaw", "version": appVersion]],
            "title": title,
            "format": format.mimeType,
            "assertions": [
                [
                    "label": "c2pa.actions",
                    "data": [
                        "actions": [
                            ["action": "c2pa.created", "digitalSourceType": digitalCapture, "when": when],
                            ["action": "c2pa.edited", "when": when,
                             "description": source.edit, "parameters": parameters]
                        ]
                    ]
                ],
                [
                    "label": derivedAssertionLabel,
                    "data": derived
                ]
            ]
        ]
        let finite = CanonicalJSON.droppingNonFiniteNumbers(manifest) ?? manifest
        let data = try JSONSerialization.data(withJSONObject: finite, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }
}
