import Foundation
import Testing
@testable import MoriartyKit

@Suite("Ingest, store and export")
struct EvidenceFlowTests {
    let dir: URL
    let store: EvidenceStore
    let ingestor: EvidenceIngestor
    let identity: SigningIdentity

    init() throws {
        dir = try Fixtures.tempDirectory()
        store = try EvidenceStore(root: dir.appendingPathComponent("store"))
        identity = try SigningIdentity.ephemeral()
        ingestor = EvidenceIngestor(store: store, signer: ProvenanceSigner(identity: identity, timestampAuthority: nil))
    }

    func capture() async throws -> EvidenceItem {
        let raw = dir.appendingPathComponent("capture-\(UUID().uuidString).wav")
        try Fixtures.wav(at: raw)
        let item = try await ingestor.ingest(
            unsignedFile: raw, kind: .audio, format: .wav,
            context: CaptureContext(capturedAt: Date(), deviceModel: "Test", systemVersion: "1", appVersion: "0.1.0", duration: 1)
        )
        #expect(!FileManager.default.fileExists(atPath: raw.path), "unsigned capture must be removed")
        return item
    }

    @Test("Ingest stores a signed file whose hash matches the record")
    func ingest() async throws {
        let item = try await capture()
        let stored = try #require(try await store.item(id: item.id))
        #expect(stored == item)
        #expect(try Hashing.sha256Hex(ofFileAt: store.mediaURL(for: item)) == item.sha256)
        #expect(item.custody.map(\.action) == [.captured, .signed])
        #expect(item.signature.signerFingerprint == identity.fingerprint)
        #expect(item.signature.manifestLabel != nil)
        #expect(try await store.all().count == 1)
    }

    @Test("Export bundle has a checkable SHA256SUMS and logs the export")
    func export() async throws {
        let item = try await capture()
        let exporter = EvidenceBundleExporter(store: store, signerChainPEM: identity.certificateChainPEM, appVersion: "0.1.0")
        let bundle = try await exporter.makeBundle(items: [item], in: dir.appendingPathComponent("out"))

        let sums = try String(contentsOf: bundle.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        let lines = sums.split(separator: "\n")
        #expect(lines.count >= 5)
        for line in lines {
            let parts = line.split(separator: " ", maxSplits: 1)
            let path = parts[1].trimmingCharacters(in: .whitespaces)
            #expect(try Hashing.sha256Hex(ofFileAt: bundle.appendingPathComponent(path)) == String(parts[0]), "\(path)")
        }
        #expect(sums.contains(item.sha256))
        #expect(sums.contains("content-credentials.json"))

        let zip = try EvidenceBundleExporter.zip(bundle, to: dir.appendingPathComponent("bundle.zip"))
        #expect((try FileManager.default.attributesOfItem(atPath: zip.path)[.size] as? NSNumber)?.intValue ?? 0 > 0)

        let updated = try #require(try await store.item(id: item.id))
        #expect(updated.custody.last?.action == .exported)
    }

    @Test("Export refuses a file that changed after capture")
    func exportDetectsChange() async throws {
        let item = try await capture()
        let url = store.mediaURL(for: item)
        var bytes = try Data(contentsOf: url)
        bytes[bytes.count - 10] ^= 0x01
        try bytes.write(to: url)

        let exporter = EvidenceBundleExporter(store: store, signerChainPEM: identity.certificateChainPEM, appVersion: "0.1.0")
        await #expect(throws: EvidenceStoreError.self) {
            _ = try await exporter.makeBundle(items: [item], in: dir.appendingPathComponent("out"))
        }
    }
}

@Suite("Capture inbox")
struct CaptureInboxTests {
    @Test("Queued captures are signed in order and leave the inbox")
    func process() async throws {
        let dir = try Fixtures.tempDirectory()
        let store = try EvidenceStore(root: dir.appendingPathComponent("store"))
        let inbox = try CaptureInbox(root: dir.appendingPathComponent("inbox"))
        let ingestor = EvidenceIngestor(store: store, signer: ProvenanceSigner(identity: try .ephemeral(), timestampAuthority: nil))

        for offset in [20.0, 10.0] {
            let raw = dir.appendingPathComponent("\(offset).wav")
            try Fixtures.wav(at: raw)
            try await inbox.enqueue(
                file: raw, kind: .audio, format: .wav,
                context: CaptureContext(capturedAt: Date(timeIntervalSince1970: offset), deviceModel: "T", systemVersion: "1", appVersion: "0")
            )
            #expect(!FileManager.default.fileExists(atPath: raw.path))
        }
        #expect(await inbox.pending().count == 2)

        let signed = await inbox.process(with: ingestor)
        #expect(signed.map(\.createdAt.timeIntervalSince1970) == [10, 20])
        #expect(await inbox.pending().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: inbox.root.path).isEmpty)
        #expect(try await store.all().count == 2)
    }
}
