import Foundation

/// The facts a proof report states, assembled from library items and fresh checks of their
/// files. It states only what was checked when it was made: a time or place is given as
/// signed when the signature holds, and otherwise marked as the library's own record.
public struct ProofReport: Sendable {
    /// What the report covers, in words: "Folder “Flat 3”", "4 selected items".
    public var scope: String
    public var generatedAt: Date
    public var appVersion: String
    public var entries: [Entry]
    public var summary: Summary

    public struct Entry: Sendable, Identifiable {
        public var id: UUID
        public var kind: EvidenceItem.Kind
        public var title: String
        public var mimeType: String
        public var sha256: String
        public var verdict: IntegrityVerdict
        /// When it was captured (or, for a copy, made), and whether the signature says so.
        public var time: Date
        public var timeIsSigned: Bool
        public var location: Location
        public var camera: String?
        public var timestamp: TimestampStatus
        public var markers: Int
        public var hasNotes: Bool
        public var duration: TimeInterval?
        public var sequence: Int?
        /// For a copy: the SHA-256 of the capture it was made from, and the edit.
        public var copyOf: String?
        public var edit: String?

        public var isCopy: Bool { copyOf != nil }
    }

    public enum Location: Sendable, Equatable {
        /// Signed into the capture: latitude, longitude, accuracy in metres.
        case signed(latitude: Double, longitude: Double, accuracy: Double?)
        /// In the library's record, but not confirmed by a signature that holds.
        case recordedOnly(latitude: Double, longitude: Double, accuracy: Double?)
        case notRecorded
        /// Copies never carry the original's place.
        case notCarriedOver
    }

    public enum TimestampStatus: Sendable, Equatable {
        /// A trusted timestamp read from the file's own signature.
        case verified(String)
        /// The library records one, but none could be read from a signature that holds.
        case recordedNotConfirmed
        /// None: the time rests on the phone's clock.
        case none
    }

    public struct Summary: Sendable, Equatable {
        public var count: Int
        public var photos: Int
        public var videos: Int
        public var recordings: Int
        public var copies: Int
        public var first: Date?
        public var last: Date?
        public var intact: Int
        public var altered: Int
        public var unchecked: Int
        public var changedBeforeSigning: Int
        /// Distinct signing keys, read from signatures that hold.
        public var keyFingerprints: [String]
    }

    /// Builds the report. `checks` holds a fresh `ItemCheck` per item; an item without one is
    /// counted as not checked, never as intact.
    public static func assemble(items: [EvidenceItem], checks: [UUID: ItemCheck], scope: String,
                                generatedAt: Date, appVersion: String) -> ProofReport {
        let ordered = items.sorted { $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString : $0.createdAt < $1.createdAt }
        let entries = ordered.map { entry($0, check: checks[$0.id]) }
        var keys: [String] = []
        for item in ordered {
            if let key = checks[item.id]?.keyFingerprint, !keys.contains(key) { keys.append(key) }
        }
        func count(_ match: (IntegrityVerdict) -> Bool) -> Int { entries.filter { match($0.verdict) }.count }
        let summary = Summary(
            count: entries.count,
            photos: ordered.filter { $0.kind == .photo && $0.derivedFrom == nil }.count,
            videos: ordered.filter { $0.kind == .video && $0.derivedFrom == nil }.count,
            recordings: ordered.filter { $0.kind == .audio && $0.derivedFrom == nil }.count,
            copies: ordered.filter { $0.derivedFrom != nil }.count,
            first: entries.map(\.time).min(),
            last: entries.map(\.time).max(),
            intact: count { $0 == .intact },
            altered: count { $0 == .altered },
            unchecked: count { if case .unchecked = $0 { true } else { false } },
            changedBeforeSigning: count { $0 == .changedBeforeSigning },
            keyFingerprints: keys
        )
        return ProofReport(scope: scope, generatedAt: generatedAt, appVersion: appVersion, entries: entries, summary: summary)
    }

    static func entry(_ item: EvidenceItem, check: ItemCheck?) -> Entry {
        let verdict = check?.verdict ?? .unchecked(reason: "Not checked.")
        let holds = check?.signatureHolds ?? false
        let signed = holds ? check?.signed ?? .init() : .init()

        let location: Location
        if item.derivedFrom != nil {
            location = .notCarriedOver
        } else if let lat = signed.latitude, let lon = signed.longitude {
            location = .signed(latitude: lat, longitude: lon, accuracy: signed.horizontalAccuracy)
        } else if let recorded = item.location {
            location = .recordedOnly(latitude: recorded.latitude, longitude: recorded.longitude, accuracy: recorded.horizontalAccuracy)
        } else {
            location = .notRecorded
        }

        let timestamp: TimestampStatus
        if let time = signed.timestamp {
            timestamp = .verified(time)
        } else if item.signature.timestamped {
            timestamp = .recordedNotConfirmed
        } else {
            timestamp = .none
        }

        return Entry(
            id: item.id, kind: item.kind, title: item.title, mimeType: item.mimeType, sha256: item.sha256, verdict: verdict,
            time: signed.capturedAt ?? item.createdAt, timeIsSigned: signed.capturedAt != nil,
            location: location, camera: signed.camera, timestamp: timestamp,
            markers: item.markers?.count ?? 0, hasNotes: !item.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            duration: item.duration, sequence: item.sequence?.number,
            copyOf: item.derivedFrom.map { signed.sourceSHA256 ?? $0.sourceSHA256 }, edit: item.derivedFrom?.edit
        )
    }

    /// Steps anyone can follow to check the files without this app or this report. They are
    /// things the reader does; the app contacts none of these services.
    public static let verificationSteps: [String] = [
        "Get the original files. A Jackdaw export bundle holds each one byte for byte, with a SHA256SUMS list.",
        "Hash each file and compare the result with the SHA-256 printed for it here (the QR code beside each entry holds the same value): shasum -a 256 <file> on macOS or Linux, certutil -hashfile <file> SHA256 on Windows.",
        "Check each file's Content Credentials: upload it at contentcredentials.org/verify, or run the open-source c2patool <file>. “Valid” means the file is exactly as it was signed.",
        "Check who signed: the signer is a self-signed key held in the capturing iPhone, so validators call it untrusted (nobody vouches for the identity; it does not mean a change). Compare the key fingerprint above with the one in the export's README.txt or signer-chain.pem.",
    ]

    /// What the report is and is not, for its cover.
    public static let disclaimer = "Each file was hashed again and its Content Credentials (C2PA) were checked on the iPhone that holds it, without a network connection, when this report was made. This PDF is not itself signed: the media files are. Rely on the files, using the steps below."
}
