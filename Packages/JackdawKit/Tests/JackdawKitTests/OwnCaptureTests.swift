import CryptoKit
import Foundation
import Security
import Testing
import X509
@testable import JackdawKit

@Suite("Own captures")
struct OwnCaptureTests {
    /// A JPEG carrying this app's capture assertion, signed by `identity`.
    func capture(signedBy identity: SigningIdentity) throws -> VerificationReport {
        let dir = try Fixtures.tempDirectory()
        let source = dir.appendingPathComponent("a.jpg"), signed = dir.appendingPathComponent("s.jpg")
        try Fixtures.image(type: .jpeg, at: source)
        let manifest = """
        {"claim_generator_info":[{"name":"Jackdaw"}],"assertions":[\
        {"label":"c2pa.actions","data":{"actions":[{"action":"c2pa.created","digitalSourceType":"http://cv.iptc.org/newscodes/digitalsourcetype/digitalCapture"}]}},\
        {"label":"\(ManifestFactory.captureAssertionLabel)","data":{"device_model":"iPhone"}}]}
        """
        _ = try ProvenanceSigner(identity: identity, timestampAuthority: nil)
            .sign(source: source, destination: signed, mimeType: "image/jpeg", manifestJSON: manifest)
        return try ProvenanceVerifier.verify(fileAt: signed, mimeType: "image/jpeg")
    }

    @Test("Someone else's key can't pass a file off as this phone's capture")
    func forged() throws {
        let mine = try SigningIdentity.ephemeral(), theirs = try SigningIdentity.ephemeral()
        let forged = try capture(signedBy: theirs)
        #expect(forged.isIntact)
        #expect(forged.declaresCapture)
        #expect(!forged.isOwnCapture(of: mine))
        #expect(try capture(signedBy: mine).isOwnCapture(of: mine))
        #expect(!forged.isOwnCapture(of: nil))
    }

    /// A software identity whose leaf certificate copies `victim`'s serial number, issuer and
    /// subject names, on a key of its own: everything c2pa reports about a signer, forged.
    func impostor(of victim: SigningIdentity) throws -> SigningIdentity {
        let victimLeaf = try Certificate(derEncoded: [UInt8](SigningIdentity.pemBlocks(victim.certificateChainPEM)[0]))
        let root = P256.Signing.PrivateKey()
        let rootName = victimLeaf.issuer
        let rootCert = try Certificate(
            version: .v3, serialNumber: Certificate.SerialNumber(), publicKey: .init(root.publicKey),
            notValidBefore: Date().addingTimeInterval(-300), notValidAfter: Date().addingTimeInterval(86_400),
            issuer: rootName, subject: rootName, signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                BasicConstraints.isCertificateAuthority(maxPathLength: 1)
                KeyUsage(keyCertSign: true, cRLSign: true)
                SubjectKeyIdentifier(hash: Certificate.PublicKey(root.publicKey))
            },
            issuerPrivateKey: .init(root))
        var error: Unmanaged<CFError>?
        let key = try #require(SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
                                                      kSecAttrKeySizeInBits: 256] as CFDictionary, &error))
        let publicKey = try #require(SecKeyCopyPublicKey(key))
        let x963 = try #require(SecKeyCopyExternalRepresentation(publicKey, nil) as Data?)
        let leaf = try Certificate(
            version: .v3, serialNumber: victimLeaf.serialNumber,
            publicKey: .init(try P256.Signing.PublicKey(x963Representation: x963)),
            notValidBefore: Date().addingTimeInterval(-300), notValidAfter: Date().addingTimeInterval(86_400),
            issuer: rootName, subject: victimLeaf.subject, signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                BasicConstraints.notCertificateAuthority
                KeyUsage(digitalSignature: true)
                try ExtendedKeyUsage([.emailProtection])
                SubjectKeyIdentifier(hash: Certificate.PublicKey(try P256.Signing.PublicKey(x963Representation: x963)))
                AuthorityKeyIdentifier(keyIdentifier: ArraySlice(Insecure.SHA1.hash(data: root.publicKey.x963Representation)))
            },
            issuerPrivateKey: .init(root))
        let pem = try leaf.serializeAsPEM().pemString + "\n" + rootCert.serializeAsPEM().pemString
        return SigningIdentity(privateKey: key, certificateChainPEM: pem, isHardwareBacked: false)
    }

    @Test("A certificate that copies this phone's serial and names, on another key, is not this phone")
    func copiedSerial() throws {
        let mine = try SigningIdentity.ephemeral()
        let fake = try impostor(of: mine)
        let report = try capture(signedBy: fake)
        #expect(report.isIntact)
        #expect(report.signerSerialNumber == mine.leafSerialNumber)
        #expect(!report.isOwnCapture(of: mine))
    }

    @Test("A reissued certificate for the same key still recognises earlier captures")
    func reissued() throws {
        let mine = try SigningIdentity.ephemeral()
        let report = try capture(signedBy: mine)
        let reissued = SigningIdentity(privateKey: mine.privateKey,
                                       certificateChainPEM: try SigningIdentity.makeCertificateChain(for: mine.privateKey, subject: .anonymous),
                                       isHardwareBacked: false)
        #expect(reissued.leafSerialNumber != mine.leafSerialNumber)
        #expect(report.isOwnCapture(of: reissued))
    }

    @Test("Damaged signature data reads as no certificate, never a crash")
    func damaged() {
        var random = SystemRandomNumberGenerator()
        for length in [0, 1, 7, 8, 9, 64, 4096] {
            let bytes = (0..<length).map { _ in UInt8.random(in: 0...255, using: &random) }
            _ = SignerCertificate.leaf(fromCOSESign1: Data(bytes))
            _ = JUMBF.content(in: bytes, path: ["c2pa", "x", "c2pa.signature"], type: "cbor")
        }
        // Lengths that claim more than is there.
        #expect(JUMBF.content(in: [0, 0, 0, 200, 0x6a, 0x75, 0x6d, 0x62, 0, 0], path: ["c2pa"], type: "cbor") == nil)
        #expect(SignerCertificate.leaf(fromCOSESign1: Data([0x84, 0x5b, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff])) == nil)
        // Deep nesting stops at the limit.
        #expect(SignerCertificate.leaf(fromCOSESign1: Data(Array(repeating: 0x81, count: 10_000))) == nil)
    }

    @Test("Serial numbers are written in decimal, as c2pa reports them")
    func decimal() {
        #expect(SigningIdentity.decimal(bigEndian: []) == "0")
        #expect(SigningIdentity.decimal(bigEndian: [0x00, 0xff]) == "255")
        #expect(SigningIdentity.decimal(bigEndian: [0x01, 0x00, 0x00]) == "65536")
        let hex = "0bc98bf0bb9cd49dc9ceb132dadda68f5022115f"
        let bytes = stride(from: 0, to: hex.count, by: 2).map { UInt8(hex.dropFirst($0).prefix(2), radix: 16)! }
        #expect(SigningIdentity.decimal(bigEndian: bytes) == "67293538788859411611352926687116887672332882271")
    }
}
