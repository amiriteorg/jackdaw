import Foundation
import Testing
import ImageIO
import UniformTypeIdentifiers
@testable import JackdawKit

@Suite("Derived copies")
struct DerivedCopyTests {
    @Test("A covered copy is signed, names its source by hash only, and leaves the sequence alone")
    func coveredCopy() async throws {
        let dir = try Fixtures.tempDirectory()
        let store = try EvidenceStore(root: dir.appendingPathComponent("store"))
        let ingestor = EvidenceIngestor(store: store, signer: ProvenanceSigner(identity: try SigningIdentity.ephemeral(), timestampAuthority: nil))

        let raw = dir.appendingPathComponent("capture.jpg")
        try Fixtures.image(type: .jpeg, at: raw)
        let location = CaptureLocation(latitude: 50.45, longitude: 30.52, horizontalAccuracy: 5, altitude: nil, timestamp: Date())
        let source = try await ingestor.ingest(
            unsignedFile: raw, kind: .photo, format: .jpeg,
            context: CaptureContext(capturedAt: Date(), location: location, deviceModel: "SecretPhone1,1",
                                    systemVersion: "1", appVersion: "0.1", captureSettings: ["camera": "Back"])
        )

        let rendered = dir.appendingPathComponent("rendered.jpg")
        try Fixtures.image(type: .jpeg, at: rendered)
        let copy = try await ingestor.ingestDerived(
            unsignedFile: rendered, format: .jpeg, source: source, edit: "2 areas covered", regions: 2, appVersion: "0.1"
        )

        #expect(copy.derivedFrom?.sourceSHA256 == source.sha256)
        #expect(copy.sequence == nil)
        #expect(copy.location == nil)
        #expect(copy.custody.map(\.action) == [.derived, .signed])
        #expect(!FileManager.default.fileExists(atPath: rendered.path))

        let report = try ProvenanceVerifier.verify(fileAt: store.mediaURL(for: copy), mimeType: copy.mimeType)
        #expect(report.state == .valid)
        #expect(report.ingredientCount == 0)
        #expect(report.rawJSON.contains(source.sha256))
        #expect(report.actions.map(\.action).contains("c2pa.edited"))
        for leak in ["SecretPhone1,1", "50.45", "30.52", ManifestFactory.captureAssertionLabel] {
            #expect(!report.rawJSON.contains(leak), "copy must not carry \(leak)")
        }

        // The next capture continues the sequence from the source, not the copy.
        let next = await store.nextSequenceLink()
        #expect(next.number == (source.sequence?.number ?? 0) + 1)
        #expect(next.previousSHA256 == source.sha256)
        #expect(SequenceAudit(items: try await store.all()).isUnbroken)
    }

    @Test("An exported copy doesn't carry the original's folder or its record id")
    func exportedCopyKeepsNoTrail() async throws {
        let dir = try Fixtures.tempDirectory()
        let store = try EvidenceStore(root: dir.appendingPathComponent("store"))
        let identity = try SigningIdentity.ephemeral()
        let ingestor = EvidenceIngestor(store: store, signer: ProvenanceSigner(identity: identity, timestampAuthority: nil))
        let raw = dir.appendingPathComponent("capture.jpg")
        try Fixtures.image(type: .jpeg, at: raw)
        var source = try await ingestor.ingest(
            unsignedFile: raw, kind: .photo, format: .jpeg,
            context: CaptureContext(capturedAt: Date(), deviceModel: "Test", systemVersion: "1", appVersion: "0.1")
        )
        source = try #require(try await store.update(id: source.id) { $0.folder = "Source K." })
        let rendered = dir.appendingPathComponent("rendered.jpg")
        try Fixtures.image(type: .jpeg, at: rendered)
        let copy = try await ingestor.ingestDerived(
            unsignedFile: rendered, format: .jpeg, source: source, edit: "1 area covered", regions: 1, appVersion: "0.1"
        )

        let bundle = try await EvidenceBundleExporter(store: store, signerChainPEM: identity.certificateChainPEM, appVersion: "0.1")
            .makeBundle(items: [copy], in: dir.appendingPathComponent("out"))
        let files = try FileManager.default.subpathsOfDirectory(atPath: bundle.path)
            .filter { $0.hasSuffix(".json") || $0.hasSuffix(".txt") }
        #expect(!files.isEmpty)
        for file in files {
            let text = try String(contentsOf: bundle.appendingPathComponent(file), encoding: .utf8)
            for leak in ["Source K.", source.id.uuidString] {
                #expect(!text.contains(leak), "\(file) carries \(leak)")
            }
        }
        // The copy still names its original by fingerprint.
        let index = try String(contentsOf: bundle.appendingPathComponent("bundle.json"), encoding: .utf8)
        #expect(index.contains(source.sha256))
    }

    @Test("A trimmed recording is signed as a copy with its own length and the stretch it kept")
    func trimmedCopy() async throws {
        let dir = try Fixtures.tempDirectory()
        let store = try EvidenceStore(root: dir.appendingPathComponent("store"))
        let ingestor = EvidenceIngestor(store: store, signer: ProvenanceSigner(identity: try SigningIdentity.ephemeral(), timestampAuthority: nil))
        let raw = dir.appendingPathComponent("capture.wav")
        try Fixtures.wav(at: raw)
        let location = CaptureLocation(latitude: 50.45, longitude: 30.52, horizontalAccuracy: 5, altitude: nil, timestamp: Date())
        let source = try await ingestor.ingest(
            unsignedFile: raw, kind: .audio, format: .wav,
            context: CaptureContext(capturedAt: Date(), location: location, deviceModel: "SecretPhone1,1",
                                    systemVersion: "1", appVersion: "0.1", duration: 1)
        )
        let trimmed = dir.appendingPathComponent("trimmed.wav")
        let length = try AudioEditor.copyWAV(from: store.mediaURL(for: source), to: trimmed, keep: 0.25..<0.75)
        let copy = try await ingestor.ingestDerived(
            unsignedFile: trimmed, format: .wav, source: source, edit: "Trimmed to 00:00–00:00", regions: 0, appVersion: "0.1",
            duration: length, method: ManifestFactory.DerivedMethod.audio, details: ["kept_seconds": "0.25-0.75"]
        )
        #expect(copy.duration == 0.5)
        let report = try ProvenanceVerifier.verify(fileAt: store.mediaURL(for: copy), mimeType: copy.mimeType)
        #expect(report.state == .valid)
        #expect(report.ingredientCount == 0)
        #expect(report.rawJSON.contains("0.25-0.75"))
        #expect(report.rawJSON.contains("PCM samples copied"))
        for leak in ["SecretPhone1,1", "50.45", "30.52", ManifestFactory.captureAssertionLabel] {
            #expect(!report.rawJSON.contains(leak), "copy must not carry \(leak)")
        }
    }

    @Test("Items written before folders, copies and stars existed still decode")
    func oldRecordDecodes() throws {
        let item = EvidenceItem(
            id: UUID(), kind: .audio, createdAt: Date(), fileName: "a.wav", mimeType: "audio/wav", sha256: "ab", byteCount: 1,
            signature: SignatureRecord(signedAt: Date(), timestamped: false, timestampAuthority: nil, signerFingerprint: "f", manifestLabel: nil),
            title: "t"
        )
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as! [String: Any]
        json.removeValue(forKey: "derivedFrom"); json.removeValue(forKey: "folder"); json.removeValue(forKey: "starred")
        let decoded = try JSONDecoder().decode(EvidenceItem.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.folder == nil && decoded.derivedFrom == nil)
        #expect(!decoded.isStarred)
    }

    @Test("Covering paints solid black and drops every piece of source metadata")
    func renderStripsMetadata() throws {
        let dir = try Fixtures.tempDirectory()
        // A source with GPS and EXIF, the kind of metadata a copy must not carry.
        let plain = dir.appendingPathComponent("plain.jpg")
        try Fixtures.image(type: .jpeg, at: plain)
        let tagged = dir.appendingPathComponent("tagged.jpg")
        let src = try #require(CGImageSourceCreateWithURL(plain as CFURL, nil))
        let dest = try #require(CGImageDestinationCreateWithURL(tagged as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImageFromSource(dest, src, 0, [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 50.45, kCGImagePropertyGPSLongitude: 30.52],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "secret"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "SecretPhone1,1"]
        ] as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
        let taggedProps = CGImageSourceCopyPropertiesAtIndex(try #require(CGImageSourceCreateWithURL(tagged as CFURL, nil)), 0, nil) as? [CFString: Any]
        #expect(taggedProps?[kCGImagePropertyGPSDictionary] != nil, "fixture must actually carry GPS")

        let out = dir.appendingPathComponent("covered.jpg")
        try CoverRenderer.render(source: tagged, regions: [CGRect(x: 0, y: 0, width: 0.5, height: 0.5)], to: out)

        let result = try #require(CGImageSourceCreateWithURL(out as CFURL, nil))
        let props = CGImageSourceCopyPropertiesAtIndex(result, 0, nil) as? [CFString: Any] ?? [:]
        #expect(props[kCGImagePropertyGPSDictionary] == nil)
        #expect((props[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] == nil)
        #expect((props[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifUserComment] == nil)
        let bytes = try Data(contentsOf: out)
        #expect(bytes.range(of: Data("secret".utf8)) == nil && bytes.range(of: Data("SecretPhone".utf8)) == nil)

        // Top-left quarter is black; the uncovered corner is not.
        let image = try #require(CGImageSourceCreateImageAtIndex(result, 0, nil))
        func pixel(_ x: Int, _ y: Int) -> [UInt8] {
            var p = [UInt8](repeating: 0, count: 4)
            let ctx = CGContext(data: &p, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
            return p
        }
        #expect(pixel(5, 5).prefix(3).allSatisfy { $0 < 12 })
        #expect(pixel(image.width - 3, image.height - 3).prefix(3).contains { $0 > 40 })
    }
}
