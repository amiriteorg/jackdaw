import C2PA
import Foundation
import UniformTypeIdentifiers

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

    /// One entry of the active manifest's `c2pa.actions` assertion.
    public struct Action: Sendable, Hashable {
        public var action: String
        public var digitalSourceType: String?
        public var softwareAgent: String?
        public var when: String?

        /// True when the signer itself declares the content as made or altered by a
        /// generative model (IPTC digital source types for algorithmic media).
        public var declaresGenerativeAI: Bool {
            guard let type = digitalSourceType?.lowercased() else { return false }
            return type.hasSuffix("/trainedalgorithmicmedia")
                || type.hasSuffix("/compositewithtrainedalgorithmicmedia")
                || type.hasSuffix("/algorithmicmedia")
                || type.hasSuffix("/compositesynthetic")
        }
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
    public var title: String? = nil
    public var actions: [Action] = []
    /// Number of ingredients (earlier assets this one was made from) in the active manifest.
    public var ingredientCount: Int = 0
    /// Number of manifests in the store: more than one means a recorded edit history.
    public var manifestCount: Int = 0
    /// True when the active manifest carries this app's capture assertion. Anyone can write
    /// that assertion with any key; see ``isOwnCapture(of:)``.
    public var declaresCapture: Bool = false
    /// The signing certificate's serial number, in decimal, as c2pa reports it. Anyone can
    /// put any serial in a certificate; it identifies nothing on its own.
    public var signerSerialNumber: String?
    /// The public key (X9.63) of the certificate the signature was checked against: the leaf
    /// of the signature's own certificate chain.
    public var signerPublicKey: Data?

    /// True when this is a capture signed by `identity`: it carries the capture assertion
    /// and its signature was made with that identity's key. A reissued certificate for the
    /// same key still matches; a copied serial or name on another key does not.
    public func isOwnCapture(of identity: SigningIdentity?) -> Bool {
        guard declaresCapture, let signer = signerPublicKey, let mine = identity?.publicKeyData else { return false }
        return signer == mine
    }
    /// The capture settings signed into this app's capture assertion (lens, ISO, codec…),
    /// read back from the manifest rather than from any side file.
    public var signedCaptureSettings: [String: String] = [:]
    /// The device model recorded in this app's capture assertion.
    public var signedDeviceModel: String?
    /// True when the active manifest carries this app's environmental sensor assertion.
    public var hasSensorAssertion: Bool = false
    /// SHA-256 digest of the RFC 8785 canonical sensor sidecar, when signed.
    public var signedSensorSidecarSHA256: String?
    /// Whether the signed sensor assertion, canonicalized again, hashes to that digest; nil
    /// when there is no digest to check.
    public var sensorSidecarDigestMatches: Bool?
    /// 5-second raw PCM chunk SHA-256 digests signed into WAV captures.
    public var signedAudioChunkHashes: [String] = []
    /// Per-segment sample digests signed into video captures, and the span each covers.
    public var signedVideoSegmentHashes: [String] = []
    public var signedVideoSegmentSeconds: Double?

    /// True when any action in the active manifest declares generative-AI content.
    public var declaresGenerativeAI: Bool { actions.contains(where: \.declaresGenerativeAI) }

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

    /// The format string to hand the reader for `url`, or nil when c2pa-rs can't read
    /// that kind of file. The reader takes file extensions as well as MIME types.
    public static func format(forFileAt url: URL) -> String? {
        let supported = Set(Reader.supportedMimeTypes.map { $0.lowercased() })
        let ext = url.pathExtension.lowercased()
        if !ext.isEmpty, supported.contains(ext) { return ext }
        if let mime = UTType(filenameExtension: ext)?.preferredMIMEType?.lowercased(), supported.contains(mime) {
            return mime
        }
        return nil
    }

    /// Checks a file offline. A file can point to a manifest on a server, and the SDK would
    /// fetch it (and check certificates online) by default, telling that server who opened
    /// the file and when. Here remote manifests and OCSP are off, and any request the SDK
    /// still makes is refused, so the timestamp stays the app's only network request.
    public static func verify(fileAt url: URL, mimeType: String) throws -> VerificationReport {
        try verify(fileAt: url, mimeType: mimeType, httpResolver: { _ in throw URLError(.notConnectedToInternet) })
    }

    static let offlineSettings = #"{"version":1,"verify":{"remote_manifest_fetch":false,"ocsp_fetch":false}}"#

    static func verify(fileAt url: URL, mimeType: String,
                       httpResolver: @escaping @Sendable (HTTPRequest) throws -> HTTPResponse) throws -> VerificationReport {
        do {
            let context = try C2PAContext(settings: C2PASettings(json: offlineSettings), httpResolver: httpResolver)
            let reader = try Reader(context: context, format: mimeType, stream: try Stream(readFrom: url))
            let json = try reader.json()
            var report = try report(fromReaderJSON: json)
            if report.state != .missing, let label = report.activeManifestLabel,
               let leaf = SignerCertificate.leaf(of: reader, manifestLabel: label) {
                report.signerPublicKey = SignerCertificate.publicKey(ofCertificate: leaf)
            }
            return report
        } catch let error as C2PAError {
            if case .api(let message) = error, message.contains("JumbfNotFound") || message.contains("ManifestNotFound") {
                return VerificationReport(state: .missing, failures: [], informational: [], rawJSON: "")
            }
            throw error
        }
    }

    static func report(fromReaderJSON json: String) throws -> VerificationReport {
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] ?? [:]
        let active = object["active_manifest"] as? String
        let manifests = object["manifests"] as? [String: Any]
        let manifest = active.flatMap { manifests?[$0] as? [String: Any] }
        let signature = manifest?["signature_info"] as? [String: Any]
        let generator = (manifest?["claim_generator_info"] as? [[String: Any]])?.first
        let assertions = manifest?["assertions"] as? [[String: Any]] ?? []
        let captureData = assertions.first { ($0["label"] as? String) == ManifestFactory.captureAssertionLabel }?["data"] as? [String: Any]
        let actions: [VerificationReport.Action] = assertions
            .filter { ($0["label"] as? String)?.hasPrefix("c2pa.actions") == true }
            .flatMap { (($0["data"] as? [String: Any])?["actions"] as? [[String: Any]]) ?? [] }
            .map { entry in
                let agent: String?
                if let name = entry["softwareAgent"] as? String {
                    agent = name
                } else if let info = entry["softwareAgent"] as? [String: Any] {
                    agent = [info["name"] as? String, info["version"] as? String].compactMap { $0 }.joined(separator: " ")
                } else {
                    agent = nil
                }
                return VerificationReport.Action(
                    action: entry["action"] as? String ?? "",
                    digitalSourceType: entry["digitalSourceType"] as? String,
                    softwareAgent: agent,
                    when: entry["when"] as? String
                )
            }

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

        let sensorData = assertions.first { ($0["label"] as? String) == ManifestFactory.sensorsAssertionLabel }?["data"]
        let signedDigest = captureData?["sensor_sidecar_sha256"] as? String
        var digestMatches: Bool?
        if let signedDigest {
            digestMatches = sensorData.flatMap { try? CanonicalJSON.sha256Hex(of: $0) } == signedDigest
        }

        var report = VerificationReport(
            state: state,
            activeManifestLabel: active,
            issuer: signature?["issuer"] as? String,
            commonName: signature?["common_name"] as? String,
            signedAt: signature?["time"] as? String,
            claimGenerator: [generator?["name"] as? String, generator?["version"] as? String]
                .compactMap { $0 }.joined(separator: " "),
            failures: failures,
            informational: informational,
            rawJSON: json,
            title: manifest?["title"] as? String,
            actions: actions,
            ingredientCount: (manifest?["ingredients"] as? [Any])?.count ?? 0,
            manifestCount: manifests?.count ?? 0,
            declaresCapture: assertions.contains { ($0["label"] as? String) == ManifestFactory.captureAssertionLabel },
            signerSerialNumber: signature?["cert_serial_number"] as? String,
            signedCaptureSettings: ((captureData?["capture_settings"] as? [String: Any]) ?? [:]).mapValues { "\($0)" },
            signedDeviceModel: captureData?["device_model"] as? String,
            hasSensorAssertion: assertions.contains { ($0["label"] as? String) == ManifestFactory.sensorsAssertionLabel },
            signedSensorSidecarSHA256: captureData?["sensor_sidecar_sha256"] as? String,
            signedAudioChunkHashes: (captureData?["audio_chunk_sha256_5s"] as? [String]) ?? []
        )
        report.sensorSidecarDigestMatches = digestMatches
        let segments = assertions.first { ($0["label"] as? String) == ManifestFactory.videoSegmentsAssertionLabel }?["data"] as? [String: Any]
        report.signedVideoSegmentHashes = (segments?["sha256"] as? [String]) ?? []
        report.signedVideoSegmentSeconds = (segments?["segment_seconds"] as? NSNumber)?.doubleValue
        return report
    }
}
