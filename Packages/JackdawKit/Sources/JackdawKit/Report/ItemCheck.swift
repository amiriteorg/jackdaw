import Foundation

/// A fresh check of one library item: its file hashed again and its Content Credentials read
/// back, and what the signature vouches for. Everything a report or a comparison says about
/// an item's state comes from here, made at the moment it is shown, never from the record.
public struct ItemCheck: Sendable, Hashable {
    public var checkedAt: Date
    public var verdict: IntegrityVerdict
    /// The file's SHA-256 now; nil when it couldn't be read.
    public var currentSHA256: String?
    /// The Content Credentials as read back; nil when they couldn't be read.
    public var report: VerificationReport?
    /// SHA-256 of the signing key (SubjectPublicKeyInfo, as openssl prints it), read from the
    /// file's own signature. Only for a signature that checks out.
    public var keyFingerprint: String?
    /// What the signed manifest says, read from it rather than from the library record.
    /// Empty unless the signature checks out.
    public var signed: SignedFacts

    /// Facts read from a manifest whose signature checks out.
    public struct SignedFacts: Sendable, Hashable {
        public var capturedAt: Date?
        public var latitude: Double?
        public var longitude: Double?
        public var horizontalAccuracy: Double?
        /// The lens, as the capture settings name it ("Back Wide").
        public var camera: String?
        /// For a copy: the SHA-256 of the capture it was made from.
        public var sourceSHA256: String?
        /// The time of the trusted timestamp in the signature, as c2pa reports it: `time` in
        /// the signature info comes from a timestamp token, and is absent without one.
        public var timestamp: String?

        public init(capturedAt: Date? = nil, latitude: Double? = nil, longitude: Double? = nil, horizontalAccuracy: Double? = nil,
                    camera: String? = nil, sourceSHA256: String? = nil, timestamp: String? = nil) {
            self.capturedAt = capturedAt
            self.latitude = latitude
            self.longitude = longitude
            self.horizontalAccuracy = horizontalAccuracy
            self.camera = camera
            self.sourceSHA256 = sourceSHA256
            self.timestamp = timestamp
        }

        public var hasLocation: Bool { latitude != nil && longitude != nil }
    }

    public init(checkedAt: Date, verdict: IntegrityVerdict, currentSHA256: String?, report: VerificationReport?,
                keyFingerprint: String?, signed: SignedFacts) {
        self.checkedAt = checkedAt
        self.verdict = verdict
        self.currentSHA256 = currentSHA256
        self.report = report
        self.keyFingerprint = keyFingerprint
        self.signed = signed
    }

    /// True when the signature and the recorded hash both check out (a capture changed
    /// before signing still has a sound signature over what was signed).
    public var signatureHolds: Bool {
        switch verdict {
        case .intact, .changedBeforeSigning: true
        case .altered, .unchecked: false
        }
    }

    /// Checks `item`'s file at `url`. Reads only; makes no network request (the verifier
    /// refuses any) and writes nothing.
    public static func run(_ item: EvidenceItem, fileAt url: URL, now: Date = Date()) -> ItemCheck {
        let report = try? ProvenanceVerifier.verify(fileAt: url, mimeType: item.mimeType)
        let current = try? Hashing.sha256Hex(ofFileAt: url)
        let verdict = IntegrityVerdict.of(recorded: item.sha256, current: current, report: report)
        var check = ItemCheck(checkedAt: now, verdict: verdict, currentSHA256: current, report: report,
                              keyFingerprint: nil, signed: SignedFacts())
        if check.signatureHolds, let report {
            check.signed = signedFacts(report)
            check.keyFingerprint = SignerCertificate.chain(ofFileAt: url, mimeType: item.mimeType).first
                .flatMap { EvidenceBundleExporter.keyFingerprint(ofCertificate: $0) }
        }
        return check
    }

    /// The capture time, place and lens from this app's capture assertion, the source of a
    /// copy from its derived assertion, and the timestamp from the signature info.
    static func signedFacts(_ report: VerificationReport) -> SignedFacts {
        var facts = SignedFacts()
        facts.timestamp = report.signedAt
        if let camera = report.signedCaptureSettings["camera"] {
            facts.camera = camera.replacingOccurrences(of: " (physical)", with: "")
        }
        guard let object = try? JSONSerialization.jsonObject(with: Data(report.rawJSON.utf8)) as? [String: Any],
              let label = report.activeManifestLabel,
              let manifest = (object["manifests"] as? [String: Any])?[label] as? [String: Any] else { return facts }
        let assertions = manifest["assertions"] as? [[String: Any]] ?? []
        func data(_ name: String) -> [String: Any]? {
            assertions.first { ($0["label"] as? String) == name }?["data"] as? [String: Any]
        }
        if let capture = data(ManifestFactory.captureAssertionLabel) {
            facts.capturedAt = (capture["captured_at"] as? String).flatMap { try? Date($0, strategy: .iso8601) }
            if let location = capture["location"] as? [String: Any] {
                facts.latitude = (location["latitude"] as? NSNumber)?.doubleValue
                facts.longitude = (location["longitude"] as? NSNumber)?.doubleValue
                facts.horizontalAccuracy = (location["horizontal_accuracy_m"] as? NSNumber)?.doubleValue
            }
        }
        if let derived = data(ManifestFactory.derivedAssertionLabel) {
            facts.sourceSHA256 = derived["source_sha256"] as? String
        }
        return facts
    }
}

extension IntegrityVerdict: Hashable {
    public func hash(into hasher: inout Hasher) {
        switch self {
        case .intact: hasher.combine(0)
        case .altered: hasher.combine(1)
        case .unchecked(let reason): hasher.combine(2); hasher.combine(reason)
        case .changedBeforeSigning: hasher.combine(3)
        }
    }

    /// The state in one word or phrase, as the app's badge shows it.
    public var label: String {
        switch self {
        case .intact: "INTACT"
        case .altered: "ALTERED"
        case .unchecked: "CAN'T CHECK"
        case .changedBeforeSigning: "CHANGED BEFORE SIGNING"
        }
    }
}
