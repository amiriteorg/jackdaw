import CryptoKit
import Foundation
import Security

/// Loads or creates the device's persistent signing identity.
///
/// The private key is a permanent keychain item, created in the Secure Enclave when the
/// hardware has one, usable only while the device is unlocked, and never synced or
/// backed up (`ThisDeviceOnly`). The certificate chain and the subject it names sit in files
/// next to the evidence store, with the same `completeUnlessOpen` protection: the subject
/// can name the journalist.
public struct IdentityStore: Sendable {
    public let keyTag: String
    public let directory: URL

    public init(keyTag: String = "org.amirite.jackdaw.signing-key", directory: URL) {
        self.keyTag = keyTag
        self.directory = directory
    }

    private var chainURL: URL { directory.appendingPathComponent("signer-chain.pem") }
    private var subjectURL: URL { directory.appendingPathComponent("signer-subject.json") }

    /// Returns the identity, creating the key and certificate on first use. A certificate
    /// is reissued when `subject` differs from the one it was issued for; the key is kept.
    public func loadOrCreate(subject: SigningIdentity.SubjectInfo) throws -> SigningIdentity {
        let (key, hardware) = try loadOrCreateKey()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: EvidenceStore.protection)

        let storedSubject = (try? Data(contentsOf: subjectURL))
            .flatMap { try? JSONDecoder().decode(SigningIdentity.SubjectInfo.self, from: $0) }
        if storedSubject == subject,
           let chain = try? String(contentsOf: chainURL, encoding: .utf8),
           Self.chain(chain, matches: key) {
            // Files written by earlier versions had the default, weaker protection.
            if let protection = EvidenceStore.protection {
                for url in [chainURL, subjectURL] { try? FileManager.default.setAttributes(protection, ofItemAtPath: url.path) }
            }
            return SigningIdentity(privateKey: key, certificateChainPEM: chain, isHardwareBacked: hardware)
        }

        let chain = try SigningIdentity.makeCertificateChain(for: key, subject: subject)
        try Data(chain.utf8).write(to: chainURL, options: EvidenceStore.writeOptions)
        try JSONEncoder().encode(subject).write(to: subjectURL, options: EvidenceStore.writeOptions)
        return SigningIdentity(privateKey: key, certificateChainPEM: chain, isHardwareBacked: hardware)
    }

    /// Deletes the key. Files already signed stay valid; new ones get a new key.
    public func destroyKey() throws {
        let status = SecItemDelete(baseQuery() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SigningIdentityError.keychain(status)
        }
        try? FileManager.default.removeItem(at: chainURL)
        try? FileManager.default.removeItem(at: subjectURL)
    }

    // MARK: - Keychain

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: Data(keyTag.utf8),
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom
        ]
    }

    private func loadOrCreateKey() throws -> (SecKey, Bool) {
        var query = baseQuery()
        query[kSecReturnRef as String] = true
        query[kSecReturnAttributes as String] = false
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let item, CFGetTypeID(item) == SecKeyGetTypeID() {
            let key = item as! SecKey
            return (key, Self.isSecureEnclaveKey(key))
        }
        guard status == errSecItemNotFound else { throw SigningIdentityError.keychain(status) }
        return try createKey()
    }

    private func createKey() throws -> (SecKey, Bool) {
        let hardware = SecureEnclave.isAvailable
        var accessError: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            kCFAllocatorDefault,
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            hardware ? [.privateKeyUsage] : [],
            &accessError
        ) else {
            throw SigningIdentityError.keyCreationFailed(accessError?.takeRetainedValue().localizedDescription ?? "access control")
        }
        var attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: true,
                kSecAttrApplicationTag as String: Data(keyTag.utf8),
                kSecAttrAccessControl as String: access
            ] as [String: Any]
        ]
        if hardware {
            attributes[kSecAttrTokenID as String] = kSecAttrTokenIDSecureEnclave
        }
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            throw SigningIdentityError.keyCreationFailed(error?.takeRetainedValue().localizedDescription ?? "unknown")
        }
        return (key, hardware)
    }

    private static func isSecureEnclaveKey(_ key: SecKey) -> Bool {
        let attributes = SecKeyCopyAttributes(key) as? [String: Any]
        return (attributes?[kSecAttrTokenID as String] as? String) == (kSecAttrTokenIDSecureEnclave as String)
    }

    /// True when the chain's end-entity certificate carries `key`'s public key.
    static func chain(_ pem: String, matches key: SecKey) -> Bool {
        guard let leaf = SigningIdentity.pemBlocks(pem).first,
              let publicKey = SecKeyCopyPublicKey(key),
              let raw = SecKeyCopyExternalRepresentation(publicKey, nil) as Data? else { return false }
        // The X9.63 point (04 || X || Y) appears verbatim in the SubjectPublicKeyInfo.
        return leaf.range(of: raw) != nil
    }
}
