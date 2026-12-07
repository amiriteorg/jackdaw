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

    public init(
        capturedAt: Date,
        location: CaptureLocation? = nil,
        deviceModel: String,
        systemVersion: String,
        appVersion: String,
        duration: TimeInterval? = nil,
        captureSettings: [String: String] = [:],
        markers: [TimeInterval]? = nil
    ) {
        self.capturedAt = capturedAt
        self.location = location
        self.deviceModel = deviceModel
        self.systemVersion = systemVersion
        self.appVersion = appVersion
        self.duration = duration
        self.captureSettings = captureSettings
        self.markers = markers
    }
}

/// Builds the C2PA manifest definition for a fresh capture.
///
/// Built as a dictionary and serialised with JSONSerialization so no user-supplied
/// value (a title, say) can break out of a string and inject manifest fields.
public enum ManifestFactory {
    public static let captureAssertionLabel = "org.amirite.jackdaw.capture"
    static let digitalCapture = "http://cv.iptc.org/newscodes/digitalsourcetype/digitalCapture"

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
            capture["location"] = loc
        }

        let manifest: [String: Any] = [
            "claim_generator_info": [["name": "Jackdaw", "version": context.appVersion]],
            "title": title,
            "format": format.mimeType,
            "assertions": [
                [
                    "label": "c2pa.actions",
                    "data": [
                        "actions": [[
                            "action": "c2pa.created",
                            "digitalSourceType": digitalCapture,
                            "when": when
                        ]]
                    ]
                ],
                [
                    "label": captureAssertionLabel,
                    "data": capture
                ]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    public static let derivedAssertionLabel = "org.amirite.jackdaw.derived"

    /// The manifest for a copy made from a signed capture, such as one with areas covered.
    ///
    /// It deliberately does not include the source as an ingredient: an ingredient carries the
    /// source's whole manifest store (location, device, its thumbnail), which would undo the
    /// point of covering anything. The source is named by SHA-256 only, so whoever holds the
    /// original can prove the link and nobody else learns anything from it.
    public static func derivedManifestJSON(format: MediaFormat, title: String, appVersion: String, createdAt: Date,
                                           source: DerivedSource, regions: Int) throws -> String {
        let when = createdAt.formatted(.iso8601)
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
                             "description": source.edit, "parameters": ["regions_covered": regions]]
                        ]
                    ]
                ],
                [
                    "label": derivedAssertionLabel,
                    "data": [
                        "source_sha256": source.sourceSHA256,
                        "edit": source.edit,
                        "regions_covered": regions,
                        "method": "opaque fill; source metadata not carried over",
                        "created_at": when
                    ] as [String: Any]
                ]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }
}
