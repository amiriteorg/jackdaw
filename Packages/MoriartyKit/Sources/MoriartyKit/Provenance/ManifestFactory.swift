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

    public init(
        capturedAt: Date,
        location: CaptureLocation? = nil,
        deviceModel: String,
        systemVersion: String,
        appVersion: String,
        duration: TimeInterval? = nil,
        captureSettings: [String: String] = [:]
    ) {
        self.capturedAt = capturedAt
        self.location = location
        self.deviceModel = deviceModel
        self.systemVersion = systemVersion
        self.appVersion = appVersion
        self.duration = duration
        self.captureSettings = captureSettings
    }
}

/// Builds the C2PA manifest definition for a fresh capture.
///
/// Built as a dictionary and serialised with JSONSerialization so no user-supplied
/// value (a title, say) can break out of a string and inject manifest fields.
public enum ManifestFactory {
    public static let captureAssertionLabel = "com.amiriteorg.moriarty.capture"
    static let digitalCapture = "http://cv.iptc.org/newscodes/digitalsourcetype/digitalCapture"

    public static func manifestJSON(kind: EvidenceItem.Kind, format: MediaFormat, title: String, context: CaptureContext) throws -> String {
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
            "claim_generator_info": [["name": "Moriarty", "version": context.appVersion]],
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
}
