import C2PA
import CryptoKit
import Foundation
import Security

/// The device's signing identity: one P-256 key and a certificate chain for it.
///
/// On hardware the key lives in the Secure Enclave and never leaves it. Where there is no
/// Secure Enclave (the iOS Simulator, CI) a software key is used, and `isHardwareBacked`
/// says so, so the app can show it.
///
/// The certificate chain is self-signed: validators will report the signer as untrusted
/// until it is replaced by a certificate from a CA on the C2PA trust list.
public final class SigningIdentity: @unchecked Sendable {
    // @unchecked: every stored property is immutable after init, and SecKey is a
    // thread-safe CoreFoundation type that Swift does not mark Sendable.
    public let privateKey: SecKey
    public let certificateChainPEM: String

    /// The leaf certificate's serial number in decimal, the form c2pa reports it in.
    public var leafSerialNumber: String? {
        guard let der = Self.pemBlocks(certificateChainPEM).first,
              let certificate = SecCertificateCreateWithData(nil, der as CFData),
              let bytes = SecCertificateCopySerialNumberData(certificate, nil) as Data? else { return nil }
        return Self.decimal(bigEndian: [UInt8](bytes))
    }

    /// The public key in its external (X9.63) form, as `SignerCertificate` reads it from a
    /// signature's certificate.
    public var publicKeyData: Data? {
        guard let key = SecKeyCopyPublicKey(privateKey) else { return nil }
        return SecKeyCopyExternalRepresentation(key, nil) as Data?
    }

    /// An unsigned big-endian integer as a decimal string.
    static func decimal(bigEndian bytes: [UInt8]) -> String {
        var number = Array(bytes.drop { $0 == 0 })
        var digits: [Character] = []
        while !number.isEmpty {
            var remainder = 0
            var quotient: [UInt8] = []
            for byte in number {
                let value = remainder * 256 + Int(byte)
                let q = value / 10
                remainder = value % 10
                if !quotient.isEmpty || q > 0 { quotient.append(UInt8(q)) }
            }
            digits.append(Character(String(remainder)))
            number = quotient
        }
        return digits.isEmpty ? "0" : String(digits.reversed())
    }
    public let isHardwareBacked: Bool

    public init(privateKey: SecKey, certificateChainPEM: String, isHardwareBacked: Bool) {
        self.privateKey = privateKey
        self.certificateChainPEM = certificateChainPEM
        self.isHardwareBacked = isHardwareBacked
    }

    /// SHA-256 of the end-entity certificate (DER), lowercase hex.
    public var fingerprint: String {
        guard let der = Self.pemBlocks(certificateChainPEM).first else { return "" }
        return Hashing.sha256Hex(of: der)
    }

    /// Creates a C2PA signer that signs with this identity's key.
    public func makeSigner(timestampAuthority: URL?) throws -> Signer {
        let box = KeyBox(privateKey)
        return try Signer(
            algorithm: .es256,
            certificateChainPEM: certificateChainPEM,
            tsa: timestampAuthority
        ) { data in
            var error: Unmanaged<CFError>?
            guard let signature = SecKeyCreateSignature(
                box.key, .ecdsaSignatureMessageX962SHA256, data as CFData, &error
            ) as Data? else {
                throw SigningIdentityError.signingFailed(error?.takeRetainedValue().localizedDescription ?? "unknown")
            }
            return signature
        }
    }

    // MARK: - Creating identities

    public struct SubjectInfo: Codable, Hashable, Sendable {
        public var commonName: String
        public var organization: String
        public var country: String

        public init(commonName: String, organization: String, country: String) {
            self.commonName = commonName
            self.organization = organization
            self.country = country
        }

        /// Deliberately anonymous: a certificate is embedded in every file the app signs.
        public static let anonymous = SubjectInfo(
            commonName: "Jackdaw Field Device", organization: "Jackdaw", country: "ZZ"
        )
    }

    /// A non-persistent software identity, for tests and previews.
    public static func ephemeral(subject: SubjectInfo = .anonymous) throws -> SigningIdentity {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            throw SigningIdentityError.keyCreationFailed(error?.takeRetainedValue().localizedDescription ?? "unknown")
        }
        return SigningIdentity(
            privateKey: key,
            certificateChainPEM: try makeCertificateChain(for: key, subject: subject),
            isHardwareBacked: false
        )
    }

    static func makeCertificateChain(for privateKey: SecKey, subject: SubjectInfo) throws -> String {
        guard let publicKey = SecKeyCopyPublicKey(privateKey) else {
            throw SigningIdentityError.keyCreationFailed("no public key")
        }
        let config = CertificateManager.CertificateConfig(
            commonName: subject.commonName,
            organization: subject.organization,
            organizationalUnit: "Content Credentials",
            country: subject.country.isEmpty ? "ZZ" : subject.country,
            state: "",
            locality: "",
            validityDays: 3650
        )
        return try CertificateManager.createSelfSignedCertificateChain(for: publicKey, config: config)
    }

    static func pemBlocks(_ pem: String) -> [Data] {
        var blocks: [Data] = []
        var current: String?
        for line in pem.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("-----BEGIN") {
                current = ""
            } else if line.hasPrefix("-----END") {
                if let body = current, let data = Data(base64Encoded: body) { blocks.append(data) }
                current = nil
            } else if current != nil {
                current! += line.trimmingCharacters(in: .whitespaces)
            }
        }
        return blocks
    }
}

private final class KeyBox: @unchecked Sendable {
    let key: SecKey
    init(_ key: SecKey) { self.key = key }
}

public enum SigningIdentityError: Error, LocalizedError, Equatable {
    case keyCreationFailed(String)
    case keychain(OSStatus)
    case signingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .keyCreationFailed(let reason): "Could not create the signing key: \(reason)"
        case .keychain(let status): "Keychain error \(status)"
        case .signingFailed(let reason): "Signing failed: \(reason)"
        }
    }
}
