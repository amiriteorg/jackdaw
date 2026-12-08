import Foundation
import Testing
import UniformTypeIdentifiers
@testable import JackdawKit

@Suite("Verify any file")
struct VerifyAnyFileTests {
    @Test("Formats are recognised by extension, case-insensitively; unsupported files are refused")
    func formatDetection() {
        #expect(ProvenanceVerifier.format(forFileAt: URL(fileURLWithPath: "/x/a.JPG")) == "jpg")
        #expect(ProvenanceVerifier.format(forFileAt: URL(fileURLWithPath: "/x/a.dng")) == "dng")
        #expect(ProvenanceVerifier.format(forFileAt: URL(fileURLWithPath: "/x/a.mov")) == "mov")
        #expect(ProvenanceVerifier.format(forFileAt: URL(fileURLWithPath: "/x/a.wav")) == "wav")
        #expect(ProvenanceVerifier.format(forFileAt: URL(fileURLWithPath: "/x/a.pdf")) == "pdf")
        #expect(ProvenanceVerifier.format(forFileAt: URL(fileURLWithPath: "/x/a.txt")) == nil)
        #expect(ProvenanceVerifier.format(forFileAt: URL(fileURLWithPath: "/x/noext")) == nil)
    }

    func signed(manifest: String) throws -> URL {
        let dir = try Fixtures.tempDirectory()
        let source = dir.appendingPathComponent("in.jpg")
        try Fixtures.image(type: .jpeg, at: source)
        let out = dir.appendingPathComponent("out.jpg")
        _ = try ProvenanceSigner(identity: try .ephemeral(), timestampAuthority: nil)
            .sign(source: source, destination: out, mimeType: "image/jpeg", manifestJSON: manifest)
        return out
    }

    @Test("A file whose credentials declare generative AI is flagged, and is not our capture")
    func generativeAIFlag() throws {
        let manifest = #"""
        {"claim_generator_info":[{"name":"SomeGenerator","version":"2"}],"title":"gen.jpg","format":"image/jpeg",
         "assertions":[{"label":"c2pa.actions","data":{"actions":[{"action":"c2pa.created",
           "digitalSourceType":"http://cv.iptc.org/newscodes/digitalsourcetype/trainedAlgorithmicMedia"}]}}]}
        """#
        let url = try signed(manifest: manifest)
        let report = try ProvenanceVerifier.verify(fileAt: url, mimeType: try #require(ProvenanceVerifier.format(forFileAt: url)))
        #expect(report.isIntact)
        #expect(report.declaresGenerativeAI)
        #expect(!report.declaresCapture)
        #expect(report.title == "gen.jpg")
        #expect(report.claimGenerator == "SomeGenerator 2")
        #expect(report.manifestCount == 1)
    }

    @Test("Our own capture reports a digital-capture creation and no AI")
    func ownCapture() throws {
        let manifest = try ManifestFactory.manifestJSON(
            kind: .photo, format: .jpeg, title: "t",
            context: CaptureContext(capturedAt: Date(), deviceModel: "T", systemVersion: "1", appVersion: "0",
                                    captureSettings: ["iso": "320", "camera": "Back Camera (physical)"])
        )
        let report = try ProvenanceVerifier.verify(fileAt: try signed(manifest: manifest), mimeType: "jpg")
        #expect(report.declaresCapture)
        #expect(report.signerSerialNumber?.isEmpty == false)
        #expect(report.signedCaptureSettings == ["iso": "320", "camera": "Back Camera (physical)"])
        #expect(!report.declaresGenerativeAI)
        #expect(report.actions.first?.action == "c2pa.created")
        #expect(report.actions.first?.digitalSourceType?.hasSuffix("/digitalCapture") == true)
        #expect(report.signedDeviceModel == "T")
    }
}
