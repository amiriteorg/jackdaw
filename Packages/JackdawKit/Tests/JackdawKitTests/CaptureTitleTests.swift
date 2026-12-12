import Foundation
import Testing
@testable import JackdawKit

@Suite("A capture's library title and walkthrough step")
struct CaptureTitleTests {
    @Test("A capture for a walkthrough step records the step and its library title, unsigned")
    func walkthroughCapture() async throws {
        let dir = try Fixtures.tempDirectory()
        let store = try EvidenceStore(root: dir.appendingPathComponent("store"))
        let ingestor = EvidenceIngestor(store: store, signer: ProvenanceSigner(identity: try SigningIdentity.ephemeral(), timestampAuthority: nil))
        let raw = dir.appendingPathComponent("capture.wav")
        try Fixtures.wav(at: raw)
        let step = UUID()
        var context = CaptureContext(capturedAt: Date(), deviceModel: "T", systemVersion: "1", appVersion: "1", duration: 1)
        context.libraryTitle = "  Kitchen  "
        context.walkthroughStep = step
        let item = try await ingestor.ingest(unsignedFile: raw, kind: .audio, format: .wav, context: context)
        #expect(item.title == "Kitchen")
        #expect(item.walkthroughStep == step)
        #expect(try await store.item(id: item.id)?.walkthroughStep == step)
        let report = try ProvenanceVerifier.verify(fileAt: store.mediaURL(for: item), mimeType: item.mimeType)
        #expect(!report.rawJSON.contains("Kitchen"))
        #expect(!report.rawJSON.contains(step.uuidString))

        // A blank library title falls back to the kind and time.
        let raw2 = dir.appendingPathComponent("capture2.wav")
        try Fixtures.wav(at: raw2)
        var plain = CaptureContext(capturedAt: Date(), deviceModel: "T", systemVersion: "1", appVersion: "1", duration: 1)
        plain.libraryTitle = " "
        let second = try await ingestor.ingest(unsignedFile: raw2, kind: .audio, format: .wav, context: plain)
        #expect(second.title.hasPrefix("Audio "))
        #expect(second.walkthroughStep == nil)
    }

    @Test("Records from before walkthroughs decode with no step")
    func oldRecordsDecode() throws {
        // Whole seconds: the store's dates are ISO 8601 without fractions.
        let when = Date(timeIntervalSince1970: 1_797_000_000)
        let item = EvidenceItem(id: UUID(), kind: .photo, createdAt: when, fileName: "a.jpg", mimeType: "image/jpeg",
                                sha256: "00", byteCount: 1,
                                signature: SignatureRecord(signedAt: when, timestamped: false, timestampAuthority: nil,
                                                           signerFingerprint: "ff", manifestLabel: nil),
                                title: "Photo")
        var json = try JSONSerialization.jsonObject(with: JSONCoding.encoder().encode(item)) as! [String: Any]
        json.removeValue(forKey: "walkthroughStep")
        let decoded = try JSONCoding.decoder().decode(EvidenceItem.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.walkthroughStep == nil)
        #expect(decoded == item)
    }
}
