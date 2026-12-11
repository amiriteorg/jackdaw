import Foundation
import Testing
@testable import JackdawKit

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

    @Test("A capture made with a folder chosen is filed there, and the folder name isn't signed into it")
    func captureIntoFolder() async throws {
        let raw = dir.appendingPathComponent("capture-folder.wav")
        try Fixtures.wav(at: raw)
        var context = CaptureContext(capturedAt: Date(), deviceModel: "Test", systemVersion: "1", appVersion: "0.1.0", duration: 1)
        context.folder = "Flat 3 move-in"
        let item = try await ingestor.ingest(unsignedFile: raw, kind: .audio, format: .wav, context: context)
        #expect(item.folder == "Flat 3 move-in")
        let report = try ProvenanceVerifier.verify(fileAt: store.mediaURL(for: item), mimeType: item.mimeType)
        #expect(report.isIntact)
        #expect(!report.rawJSON.contains("Flat 3"))
    }

    @Test("Export bundle has a checkable SHA256SUMS and logs the export")
    func export() async throws {
        let item = try await capture()
        let exporter = EvidenceBundleExporter(store: store, appVersion: "0.1.0")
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

    @Test("The export carries the certificates that signed its files, not the phone's current one")
    func exportCarriesSigningChain() async throws {
        let item = try await capture()
        // Later the phone reissues its certificate, with a name, for the same key.
        let named = SigningIdentity.SubjectInfo(commonName: "Real Name", organization: "Org", country: "GB")
        let reissued = try SigningIdentity.makeCertificateChain(for: identity.privateKey, subject: named)
        let exporter = EvidenceBundleExporter(store: store, appVersion: "0.1.0")
        let bundle = try await exporter.makeBundle(items: [item], in: dir.appendingPathComponent("out"))
        let pem = try String(contentsOf: bundle.appendingPathComponent("signer-chain.pem"), encoding: .utf8)
        let signedWith = SigningIdentity.pemBlocks(identity.certificateChainPEM)
        let current = SigningIdentity.pemBlocks(reissued)
        #expect(SigningIdentity.pemBlocks(pem) == signedWith)
        #expect(!SigningIdentity.pemBlocks(pem).contains(current[0]))
    }

    @Test("The export explains itself to someone without the app: key fingerprint, Windows command, a table")
    func exportForRecipients() async throws {
        let item = try await capture()
        let bundle = try await EvidenceBundleExporter(store: store, appVersion: "0.1.0")
            .makeBundle(items: [item], in: dir.appendingPathComponent("out"))
        let readme = try String(contentsOf: bundle.appendingPathComponent("README.txt"), encoding: .utf8)
        // SHA-256 of the signing key's SubjectPublicKeyInfo, as openssl prints it.
        let spki = Data([0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x08,
                         0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00]) + (identity.publicKeyData ?? Data())
        let fingerprint = Hashing.sha256Hex(of: spki)
        #expect(readme.contains(fingerprint))
        #expect(readme.contains("certutil -hashfile"))
        let csv = try String(contentsOf: bundle.appendingPathComponent("proof.csv"), encoding: .utf8)
        let rows = csv.split(separator: "\n")
        #expect(rows.count == 2)
        #expect(rows.first?.hasPrefix("folder,file,kind,captured_utc,sha256") == true)
        #expect(rows.last?.contains(item.sha256) == true)
        #expect(rows.last?.contains(fingerprint) == true)
        let sums = try String(contentsOf: bundle.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        #expect(sums.contains("proof.csv"))
    }

    @Test("An unreadable sequence record stops signing instead of restarting the count at 1")
    func unreadableSequence() async throws {
        _ = try await capture()
        _ = try await capture()
        try Data("not json".utf8).write(to: dir.appendingPathComponent("store/sequence.json"))
        await #expect(throws: (any Error).self) { try await store.nextSequenceLink() }
    }

    @Test("A lost sequence record is rebuilt from the signed captures")
    func lostSequence() async throws {
        _ = try await capture()
        let second = try await capture()
        try FileManager.default.removeItem(at: dir.appendingPathComponent("store/sequence.json"))
        let next = try await store.nextSequenceLink()
        #expect(next.number == 3)
        #expect(next.previousSHA256 == second.sha256)
    }

    @Test("Export refuses a file that changed after capture")
    func exportDetectsChange() async throws {
        let item = try await capture()
        let url = store.mediaURL(for: item)
        var bytes = try Data(contentsOf: url)
        bytes[bytes.count - 10] ^= 0x01
        try bytes.write(to: url)

        let exporter = EvidenceBundleExporter(store: store, appVersion: "0.1.0")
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

@Suite("Signing sequence")
struct SequenceTests {
    @Test("Captures chain to the one signed before; removal shows as a gap; the link is signed")
    func chain() async throws {
        let dir = try Fixtures.tempDirectory()
        let store = try EvidenceStore(root: dir.appendingPathComponent("store"))
        let ingestor = EvidenceIngestor(store: store, signer: ProvenanceSigner(identity: try .ephemeral(), timestampAuthority: nil))
        var items: [EvidenceItem] = []
        for i in 0..<3 {
            let raw = dir.appendingPathComponent("\(i).wav")
            try Fixtures.wav(at: raw)
            items.append(try await ingestor.ingest(unsignedFile: raw, kind: .audio, format: .wav,
                context: CaptureContext(capturedAt: Date(), deviceModel: "T", systemVersion: "1", appVersion: "0")))
        }
        #expect(items.map { $0.sequence?.number } == [1, 2, 3])
        #expect(items[0].sequence?.previousSHA256 == nil)
        #expect(items[1].sequence?.previousSHA256 == items[0].sha256)
        #expect(items[2].sequence?.previousSHA256 == items[1].sha256)

        let report = try ProvenanceVerifier.verify(fileAt: store.mediaURL(for: items[2]), mimeType: "wav")
        #expect(report.rawJSON.contains(items[1].sha256), "previous hash must be signed into the manifest")

        #expect(SequenceAudit(items: items).isUnbroken)
        #expect(SequenceAudit(items: items).range == 1...3)

        let withGap = SequenceAudit(items: [items[0], items[2]])
        #expect(withGap.missing == [2])
        #expect(withGap.broken.isEmpty)

        var forged = items[2]
        forged.sequence = SequenceLink(number: 3, previousSHA256: String(repeating: "0", count: 64))
        #expect(SequenceAudit(items: [items[0], items[1], forged]).broken == [3])
        #expect(try await store.all().count == 3, "sequence.json must not be listed as an item")
    }
}
