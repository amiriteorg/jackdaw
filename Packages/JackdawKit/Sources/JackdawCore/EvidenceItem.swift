import Foundation

/// One captured piece of evidence: a signed media file plus everything recorded about it.
///
/// The media file on disk is the signed original. Nothing in this record replaces the
/// C2PA manifest embedded in that file; it is an index and a custody log around it.
public struct EvidenceItem: Codable, Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case photo, video, audio
        /// A measurement log the app wrote (the sound level meter's noise log): data, not a
        /// recording of the scene.
        case log
    }

    public let id: UUID
    public let kind: Kind
    public let createdAt: Date
    /// File name of the signed media inside the item's directory.
    public let fileName: String
    public let mimeType: String
    /// Lowercase hex SHA-256 of the signed file, taken right after signing.
    public let sha256: String
    public let byteCount: Int64
    public var duration: TimeInterval?
    /// Markers dropped while recording, in seconds from the start. Signed into the manifest.
    public var markers: [TimeInterval]?
    /// This capture's place in the device's signing sequence, signed into its manifest.
    public var sequence: SequenceLink?
    public var location: CaptureLocation?
    /// Optional environmental and optical-attitude telemetry captured at shutter release.
    public var environment: EnvironmentalContext?
    /// Optional 5-second raw PCM SHA-256 chunk hashes for audio recordings.
    public var audioChunkHashes: [String]?
    public var signature: SignatureRecord
    public var title: String
    public var notes: String
    public var transcript: Transcript?
    /// Text read from a photo on the device. Derived data, like a transcript; not signed.
    public var recognizedText: RecognizedText?
    /// Set on a copy made from another item, such as one with areas covered. A copy is not a
    /// capture: it has no place in the signing sequence.
    public var derivedFrom: DerivedSource?
    /// A folder name the user filed the item under; nil when unfiled. Not signed.
    public var folder: String?
    /// Marked by the user as a key item; nil (records from before) reads as not starred.
    /// Not signed.
    public var starred: Bool?
    /// Append-only record of what happened to this item. Use `appendCustody` to add.
    public private(set) var custody: [CustodyEvent]
    /// Names the person gave markers, by index into `markers` ("" for none). Their notes:
    /// the marker times are signed, the names are not.
    public var markerNames: [String]? = nil
    /// A summary generated from the transcript on the device. Not signed and not part of
    /// the recording.
    public var summary: GeneratedSummary? = nil
    /// The walkthrough step this was captured for; nil otherwise. Not signed.
    public var walkthroughStep: UUID?

    public init(
        id: UUID,
        kind: Kind,
        createdAt: Date,
        fileName: String,
        mimeType: String,
        sha256: String,
        byteCount: Int64,
        duration: TimeInterval? = nil,
        markers: [TimeInterval]? = nil,
        sequence: SequenceLink? = nil,
        location: CaptureLocation? = nil,
        environment: EnvironmentalContext? = nil,
        audioChunkHashes: [String]? = nil,
        signature: SignatureRecord,
        title: String,
        notes: String = "",
        transcript: Transcript? = nil,
        recognizedText: RecognizedText? = nil,
        derivedFrom: DerivedSource? = nil,
        folder: String? = nil,
        starred: Bool? = nil,
        custody: [CustodyEvent] = []
    ) {
        self.id = id
        self.kind = kind
        self.createdAt = createdAt
        self.fileName = fileName
        self.mimeType = mimeType
        self.sha256 = sha256
        self.byteCount = byteCount
        self.duration = duration
        self.markers = markers
        self.sequence = sequence
        self.location = location
        self.environment = environment
        self.audioChunkHashes = audioChunkHashes
        self.signature = signature
        self.title = title
        self.notes = notes
        self.transcript = transcript
        self.recognizedText = recognizedText
        self.derivedFrom = derivedFrom
        self.folder = folder
        self.starred = starred
        self.custody = custody
    }

    public var isStarred: Bool { starred == true }

    public mutating func appendCustody(_ event: CustodyEvent) {
        custody.append(event)
    }

    /// Everything written about the item and read from it, for finding names, numbers and
    /// links: title, notes, transcript and text read from the photo.
    public var caseText: String {
        [title, notes, transcript?.text ?? "", recognizedText?.text ?? ""]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}

/// Text read from a photo on the device, bound to the exact file it came from.
public struct RecognizedText: Codable, Hashable, Sendable {
    public var text: String
    public var createdAt: Date
    public var sourceSHA256: String

    public init(text: String, createdAt: Date, sourceSHA256: String) {
        self.text = text
        self.createdAt = createdAt
        self.sourceSHA256 = sourceSHA256
    }
}

/// Where a derived copy came from. The copy's manifest names the source by hash only, so the
/// copy carries none of the source's signed details (place, device, pixels).
public struct DerivedSource: Codable, Hashable, Sendable {
    public var sourceID: UUID
    public var sourceSHA256: String
    /// What was done, in plain words ("3 areas covered").
    public var edit: String

    public init(sourceID: UUID, sourceSHA256: String, edit: String) {
        self.sourceID = sourceID
        self.sourceSHA256 = sourceSHA256
        self.edit = edit
    }
}

/// A container format the app records and can embed Content Credentials into.
public struct MediaFormat: Codable, Hashable, Sendable {
    public var mimeType: String
    public var fileExtension: String

    public init(mimeType: String, fileExtension: String) {
        self.mimeType = mimeType
        self.fileExtension = fileExtension
    }

    /// Unprocessed Bayer sensor data.
    public static let dng = MediaFormat(mimeType: "image/x-adobe-dng", fileExtension: "dng")
    public static let jpeg = MediaFormat(mimeType: "image/jpeg", fileExtension: "jpg")
    public static let quickTime = MediaFormat(mimeType: "video/quicktime", fileExtension: "mov")
    /// Uncompressed linear PCM.
    public static let wav = MediaFormat(mimeType: "audio/wav", fileExtension: "wav")
    public static let m4a = MediaFormat(mimeType: "audio/mp4", fileExtension: "m4a")
    /// A document the app drew (the noise log), signed with Content Credentials embedded.
    public static let svg = MediaFormat(mimeType: "image/svg+xml", fileExtension: "svg")
}

/// A link in the signing sequence: each capture names the one signed before it, so a run of
/// captures proves its own order and shows where something was removed.
public struct SequenceLink: Codable, Hashable, Sendable {
    public var number: Int
    /// SHA-256 of the capture signed immediately before; nil for the first.
    public var previousSHA256: String?

    public init(number: Int, previousSHA256: String?) {
        self.number = number
        self.previousSHA256 = previousSHA256
    }
}

public struct CaptureLocation: Codable, Hashable, Sendable {
    public var latitude: Double
    public var longitude: Double
    public var horizontalAccuracy: Double
    public var altitude: Double?
    public var verticalAccuracy: Double?
    public var speed: Double?
    public var course: Double?
    public var timestamp: Date

    public init(
        latitude: Double,
        longitude: Double,
        horizontalAccuracy: Double,
        altitude: Double?,
        verticalAccuracy: Double? = nil,
        speed: Double? = nil,
        course: Double? = nil,
        timestamp: Date
    ) {
        self.latitude = latitude
        self.longitude = longitude
        self.horizontalAccuracy = horizontalAccuracy
        self.altitude = altitude
        self.verticalAccuracy = verticalAccuracy
        self.speed = speed
        self.course = course
        self.timestamp = timestamp
    }
}

public struct SignatureRecord: Codable, Hashable, Sendable {
    public var signedAt: Date
    /// Whether an RFC 3161 timestamp authority countersigned the manifest.
    public var timestamped: Bool
    public var timestampAuthority: String?
    /// SHA-256 of the signing certificate (DER), lowercase hex.
    public var signerFingerprint: String
    public var manifestLabel: String?

    public init(signedAt: Date, timestamped: Bool, timestampAuthority: String?, signerFingerprint: String, manifestLabel: String?) {
        self.signedAt = signedAt
        self.timestamped = timestamped
        self.timestampAuthority = timestampAuthority
        self.signerFingerprint = signerFingerprint
        self.manifestLabel = manifestLabel
    }
}

/// A machine transcript of an audio item. It is derived data, bound to the exact
/// audio it came from by `sourceSHA256`; it is not part of the signed manifest.
public struct Transcript: Codable, Hashable, Sendable {
    public var text: String
    public var localeIdentifier: String
    public var createdAt: Date
    public var onDevice: Bool
    public var sourceSHA256: String
    public var segments: [Segment]

    public struct Segment: Codable, Hashable, Sendable {
        public var text: String
        public var start: TimeInterval
        public var duration: TimeInterval
        public var confidence: Float

        public init(text: String, start: TimeInterval, duration: TimeInterval, confidence: Float) {
            self.text = text
            self.start = start
            self.duration = duration
            self.confidence = confidence
        }
    }

    public init(text: String, localeIdentifier: String, createdAt: Date, onDevice: Bool, sourceSHA256: String, segments: [Segment]) {
        self.text = text
        self.localeIdentifier = localeIdentifier
        self.createdAt = createdAt
        self.onDevice = onDevice
        self.sourceSHA256 = sourceSHA256
        self.segments = segments
    }
}

public struct CustodyEvent: Codable, Hashable, Sendable {
    public enum Action: String, Codable, Sendable {
        case captured, signed, timestampUnavailable, verified, transcribed, annotated, exported, derived, textRecognized
        /// An RFC 3161 timestamp over the signed file, added after signing; the file is unchanged.
        case timestampedLater
        /// A note added to the signed note history.
        case noteSigned
        /// Another phone countersigned the capture's hash.
        case witnessed
    }

    public var action: Action
    public var at: Date
    public var detail: String

    public init(_ action: Action, at: Date = Date(), detail: String = "") {
        self.action = action
        self.at = at
        self.detail = detail
    }
}
