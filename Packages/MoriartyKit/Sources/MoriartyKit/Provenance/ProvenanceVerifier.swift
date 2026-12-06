import C2PA
import Foundation

/// The result of reading back a file's Content Credentials.
public struct VerificationReport: Sendable, Hashable {
    public enum State: String, Sendable {
        /// Signature and hashes check out and the signer is on a configured trust list.
        case trusted = "Trusted"
        /// Signature and hashes check out; the signer is not on a trust list.
        case valid = "Valid"
        /// Something failed: the file was altered, or the manifest is damaged.
        case invalid = "Invalid"
        /// The file carries no C2PA manifest.
        case missing = "Missing"
    }

    public struct Status: Sendable, Hashable {
        public var code: String
        public var explanation: String?
    }

    public var state: State
    public var activeManifestLabel: String?
    public var issuer: String?
    public var commonName: String?
    public var signedAt: String?
    public var claimGenerator: String?
    /// Failures from the validation results (an untrusted self-signed signer is listed
    /// separately in `informational`, since it is expected).
    public var failures: [Status]
    public var informational: [Status]
    public var rawJSON: String

    /// A report for a file that could not be read at all.
    public static func unreadable(_ reason: String) -> VerificationReport {
        VerificationReport(state: .invalid, failures: [Status(code: "file.unreadable", explanation: reason)], informational: [], rawJSON: "")
    }

    /// True when the signature and content hashes are intact, whoever the signer is.
    public var isIntact: Bool { state == .trusted || state == .valid }
}

public enum ProvenanceVerifier {
    /// Status codes that mean "the signer's certificate is not on a trust list".
    /// They are expected for this app's self-signed identity and do not mean tampering.
    static let trustCodes: Set<String> = ["signingCredential.untrusted"]

    public static func verify(fileAt url: URL, mimeType: String) throws -> VerificationReport {
        let json: String
        do {
            let reader = try Reader(format: mimeType, stream: try Stream(readFrom: url))
            json = try reader.json()
        } catch let error as C2PAError {
            if case .api(let message) = error, message.contains("JumbfNotFound") || message.contains("ManifestNotFound") {
                return VerificationReport(state: .missing, failures: [], informational: [], rawJSON: "")
            }
            throw error
        }
        return try report(fromReaderJSON: json)
    }

    static func report(fromReaderJSON json: String) throws -> VerificationReport {
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] ?? [:]
        let active = object["active_manifest"] as? String
        let manifests = object["manifests"] as? [String: Any]
        let manifest = active.flatMap { manifests?[$0] as? [String: Any] }
        let signature = manifest?["signature_info"] as? [String: Any]
        let generator = (manifest?["claim_generator_info"] as? [[String: Any]])?.first

        let statuses = (object["validation_status"] as? [[String: Any]] ?? []).map {
            VerificationReport.Status(code: $0["code"] as? String ?? "", explanation: $0["explanation"] as? String)
        }
        let failures = statuses.filter { !trustCodes.contains($0.code) }
        let informational = statuses.filter { trustCodes.contains($0.code) }

        let state: VerificationReport.State
        switch (object["validation_state"] as? String)?.lowercased() {
        case "trusted": state = .trusted
        case "valid": state = failures.isEmpty ? .valid : .invalid
        case "invalid": state = failures.isEmpty ? .valid : .invalid
        default: state = failures.isEmpty && manifest != nil ? .valid : .invalid
        }

        return VerificationReport(
            state: state,
            activeManifestLabel: active,
            issuer: signature?["issuer"] as? String,
            commonName: signature?["common_name"] as? String,
            signedAt: signature?["time"] as? String,
            claimGenerator: [generator?["name"] as? String, generator?["version"] as? String]
                .compactMap { $0 }.joined(separator: " "),
            failures: failures,
            informational: informational,
            rawJSON: json
        )
    }
}
