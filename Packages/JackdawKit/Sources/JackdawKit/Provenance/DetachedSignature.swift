import Foundation
import Security

/// ECDSA P-256 signatures over canonical JSON, made with the phone's signing key (in the
/// Secure Enclave on hardware) and checked against the certificate shipped beside them.
///
/// Used for what is added to a capture after it was signed (notes, a witness's
/// countersignature), which can't go into the signed file without changing it.
public enum DetachedSignature {
    /// Signs the UTF-8 bytes of `payload`: ECDSA with SHA-256, the signature in X9.62 DER.
    public static func sign(_ payload: String, with identity: SigningIdentity) throws -> Data {
        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(identity.privateKey, .ecdsaSignatureMessageX962SHA256,
                                                    Data(payload.utf8) as CFData, &error) as Data? else {
            throw SigningIdentityError.signingFailed(error?.takeRetainedValue().localizedDescription ?? "unknown")
        }
        return signature
    }

    public struct Check: Sendable, Equatable {
        /// The signature was made over exactly these bytes by the key in the leaf certificate.
        public var valid: Bool
        /// SHA-256 of the leaf's public key (SubjectPublicKeyInfo), as in an export's README.
        public var keySHA256: String?
        /// The leaf certificate's common name, as written by whoever made the certificate.
        public var commonName: String?
    }

    /// Checks `signature` over `payload` against the leaf of `certificateChainPEM`. It says
    /// whose key signed, not who that is: the certificates are self-signed.
    public static func verify(_ payload: String, signature: Data, certificateChainPEM: String) -> Check {
        guard let leaf = SigningIdentity.pemBlocks(certificateChainPEM).first,
              let certificate = SecCertificateCreateWithData(nil, leaf as CFData),
              let key = SecCertificateCopyKey(certificate) else {
            return Check(valid: false, keySHA256: nil, commonName: nil)
        }
        var name: CFString?
        SecCertificateCopyCommonName(certificate, &name)
        let valid = SecKeyVerifySignature(key, .ecdsaSignatureMessageX962SHA256, Data(payload.utf8) as CFData,
                                          signature as CFData, nil)
        return Check(valid: valid, keySHA256: EvidenceBundleExporter.keyFingerprint(ofCertificate: leaf), commonName: name as String?)
    }

    /// SHA-256 of `identity`'s public key in the same form as `Check.keySHA256`.
    public static func keySHA256(of identity: SigningIdentity) -> String? {
        SigningIdentity.pemBlocks(identity.certificateChainPEM).first.flatMap(EvidenceBundleExporter.keyFingerprint(ofCertificate:))
    }

    /// SHA-256 of the public key that signed a file's Content Credentials, read from the
    /// file's own signature.
    public static func signerKeySHA256(ofFileAt url: URL, mimeType: String) -> String? {
        SignerCertificate.chain(ofFileAt: url, mimeType: mimeType).first.flatMap(EvidenceBundleExporter.keyFingerprint(ofCertificate:))
    }

    static let iso8601 = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    static func time(_ date: Date) -> String { date.formatted(iso8601) }

    static func date(_ text: String) -> Date? {
        (try? iso8601.parse(text)) ?? (try? Date.ISO8601FormatStyle().parse(text))
    }
}
