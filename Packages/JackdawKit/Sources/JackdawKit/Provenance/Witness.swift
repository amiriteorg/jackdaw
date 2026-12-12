import Foundation

/// What a phone asks another to countersign: a capture's hash, when it says it was taken,
/// and the key that signed it. Sent over a direct, encrypted local link only.
public struct WitnessRequest: Codable, Sendable, Equatable {
    public static let currentVersion = 1
    public var version: Int
    public var requestID: UUID
    public var sha256: String
    public var capturedAt: Date
    /// SHA-256 of the public key that signed the capture.
    public var requesterKeySHA256: String

    public init(requestID: UUID = UUID(), sha256: String, capturedAt: Date, requesterKeySHA256: String) {
        version = Self.currentVersion
        self.requestID = requestID
        self.sha256 = sha256
        self.capturedAt = capturedAt
        self.requesterKeySHA256 = requesterKeySHA256
    }

    /// Whether every field is what it claims to be (64 lowercase hex digits for the hashes),
    /// so a witness is never shown, or asked to sign, anything else.
    public var isWellFormed: Bool {
        version == Self.currentVersion && Witness.isSHA256Hex(sha256) && Witness.isSHA256Hex(requesterKeySHA256)
    }
}

/// The witness phone's answer: a countersignature, or a refusal.
public struct WitnessReply: Codable, Sendable, Equatable {
    public var requestID: UUID
    public var countersignature: WitnessCountersignature?

    public init(requestID: UUID, countersignature: WitnessCountersignature?) {
        self.requestID = requestID
        self.countersignature = countersignature
    }
}

/// A witness's signature over a capture's hash, kept as `witness-….json` beside it.
public struct WitnessCountersignature: Codable, Sendable, Hashable {
    public static let currentFormat = "org.amirite.jackdaw.witness/1"
    public var format: String
    /// RFC 8785 canonical JSON of what the witness signed, exactly the bytes signed.
    public var statement: String
    /// ECDSA P-256 with SHA-256 over the statement's UTF-8, X9.62 DER, base64.
    public var signature: String
    /// The witness's certificate chain (PEM, leaf first).
    public var certificateChainPEM: String

    public init(statement: String, signature: String, certificateChainPEM: String) {
        format = Self.currentFormat
        self.statement = statement
        self.signature = signature
        self.certificateChainPEM = certificateChainPEM
    }
}

/// What the witness signed, read back from the statement.
public struct WitnessStatement: Sendable, Equatable {
    public var sha256: String
    public var requesterKeySHA256: String
    public var witnessTime: Date
    public var location: CaptureLocation?
}

public enum Witness {
    static let statementFormat = "org.amirite.jackdaw.witness-statement/1"
    /// Shown instead of the certificate's name when the witness left it at the default.
    public static let anonymousName = "a Jackdaw user"
    /// The MultipeerConnectivity service type (also in Info.plist's NSBonjourServices).
    public static let serviceType = "jackdaw-wit"
    /// Largest message accepted over the link, so a peer can't make the app hold much.
    public static let maxMessageBytes = 64 * 1024

    static func isSHA256Hex(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    /// The canonical statement: the hash, the requester's key, the witness's own time, and
    /// its location only when its person chose to add it.
    static func statement(for request: WitnessRequest, at time: Date, location: CaptureLocation?) throws -> String {
        var object: [String: Any] = [
            "format": statementFormat,
            "sha256": request.sha256,
            "requester_key_sha256": request.requesterKeySHA256,
            "witness_time": DetachedSignature.time(time)
        ]
        if let location {
            object["witness_location"] = [
                "latitude": location.latitude,
                "longitude": location.longitude,
                "horizontal_accuracy_m": location.horizontalAccuracy
            ]
        }
        return try CanonicalJSON.encodeString(object)
    }

    /// The witness side: signs the statement with this phone's own key.
    public static func countersign(_ request: WitnessRequest, identity: SigningIdentity, now: Date = Date(),
                                   location: CaptureLocation? = nil) throws -> WitnessCountersignature {
        guard request.isWellFormed else { throw CocoaError(.coderInvalidValue) }
        let statement = try statement(for: request, at: now, location: location)
        let signature = try DetachedSignature.sign(statement, with: identity)
        return WitnessCountersignature(statement: statement, signature: signature.base64EncodedString(),
                                       certificateChainPEM: identity.certificateChainPEM)
    }

    public static func parse(statement: String) -> WitnessStatement? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(statement.utf8)) as? [String: Any],
              object["format"] as? String == statementFormat,
              let sha = object["sha256"] as? String, let requester = object["requester_key_sha256"] as? String,
              let time = (object["witness_time"] as? String).flatMap(DetachedSignature.date) else { return nil }
        var location: CaptureLocation?
        if let place = object["witness_location"] as? [String: Any],
           let lat = place["latitude"] as? Double, let lon = place["longitude"] as? Double {
            location = CaptureLocation(latitude: lat, longitude: lon,
                                       horizontalAccuracy: place["horizontal_accuracy_m"] as? Double ?? -1, altitude: nil,
                                       timestamp: time)
        }
        return WitnessStatement(sha256: sha, requesterKeySHA256: requester, witnessTime: time, location: location)
    }

    public struct Verification: Sendable, Equatable {
        public var valid: Bool
        /// Why it isn't valid, in plain words.
        public var problem: String?
        public var statement: WitnessStatement?
        /// The name on the witness's certificate, or "a Jackdaw user" when it is the default.
        public var witnessName: String
        public var witnessKeySHA256: String?
    }

    /// Checks a countersignature: the statement is canonical and readable, the signature is
    /// the leaf certificate's key over it, and (when given) it is about `sha256` and names
    /// `requesterKeySHA256`.
    public static func verify(_ countersignature: WitnessCountersignature, sha256: String? = nil,
                              requesterKeySHA256: String? = nil) -> Verification {
        let check = Data(base64Encoded: countersignature.signature).map {
            DetachedSignature.verify(countersignature.statement, signature: $0, certificateChainPEM: countersignature.certificateChainPEM)
        }
        let name = displayName(commonName: check?.commonName)
        func fail(_ problem: String, _ statement: WitnessStatement? = nil) -> Verification {
            Verification(valid: false, problem: problem, statement: statement, witnessName: name, witnessKeySHA256: check?.keySHA256)
        }
        guard countersignature.format == WitnessCountersignature.currentFormat,
              let canonical = try? CanonicalJSON.encodeString(JSONSerialization.jsonObject(with: Data(countersignature.statement.utf8))),
              canonical == countersignature.statement,
              let statement = parse(statement: countersignature.statement) else { return fail("The statement can't be read.") }
        guard let check, check.valid else { return fail("The signature doesn't match the statement.", statement) }
        if let sha256, statement.sha256 != sha256 { return fail("It countersigns a different file.", statement) }
        if let requesterKeySHA256, statement.requesterKeySHA256 != requesterKeySHA256 {
            return fail("It names a different signing key.", statement)
        }
        return Verification(valid: true, problem: nil, statement: statement, witnessName: name, witnessKeySHA256: check.keySHA256)
    }

    public static func displayName(commonName: String?) -> String {
        guard let name = commonName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
              name != SigningIdentity.SubjectInfo.anonymous.commonName else { return anonymousName }
        return name
    }

    public static func fileName(for countersignature: WitnessCountersignature) -> String {
        "witness-\(Hashing.sha256Hex(of: Data(countersignature.signature.utf8)).prefix(16)).json"
    }

    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(value)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        guard data.count <= maxMessageBytes else { throw CocoaError(.fileReadTooLarge) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }
}

extension EvidenceStore {
    /// Countersignatures stored beside an item, oldest first.
    public func witnesses(id: UUID) -> [WitnessCountersignature] {
        let folder = directory(for: id)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        return files
            .filter { $0.lastPathComponent.hasPrefix("witness-") && $0.pathExtension == "json" }
            .compactMap { url -> (Date, WitnessCountersignature)? in
                guard let data = try? Data(contentsOf: url),
                      let value = try? Witness.decode(WitnessCountersignature.self, from: data) else { return nil }
                return (Witness.parse(statement: value.statement)?.witnessTime ?? .distantPast, value)
            }
            .sorted { $0.0 < $1.0 }
            .map(\.1)
    }

    /// Keeps a countersignature that verifies for this item beside it and logs it.
    public func addWitness(_ countersignature: WitnessCountersignature, to id: UUID, requesterKeySHA256: String?,
                           now: Date = Date()) throws -> Witness.Verification {
        guard let item = try item(id: id) else { throw EvidenceStoreError.notFound(id) }
        let check = Witness.verify(countersignature, sha256: item.sha256, requesterKeySHA256: requesterKeySHA256)
        guard check.valid, let statement = check.statement else {
            throw WitnessError.invalid(check.problem ?? "The countersignature doesn't check out.")
        }
        let url = directory(for: id).appendingPathComponent(Witness.fileName(for: countersignature))
        try Witness.encode(countersignature).write(to: url, options: EvidenceStore.writeOptions)
        let place = statement.location == nil ? "" : "; with the witness's location"
        try update(id: id) {
            $0.appendCustody(CustodyEvent(.witnessed, at: now,
                                          detail: "Countersigned by \(check.witnessName) at \(statement.witnessTime.formatted(.iso8601))\(place); key \(check.witnessKeySHA256 ?? "unknown")"))
        }
        return check
    }
}

public enum WitnessError: Error, LocalizedError, Equatable {
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .invalid(let reason): reason
        }
    }
}
