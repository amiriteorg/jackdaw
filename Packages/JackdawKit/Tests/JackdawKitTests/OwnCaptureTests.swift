import Foundation
import Testing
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
