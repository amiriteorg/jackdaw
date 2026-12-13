import CoreGraphics
import Foundation
import Testing
@testable import JackdawKit

@Suite("Rotated, cropped and frame copies")
struct ImageEditCopyTests {
    /// 120 × 80: the left half red, the right half blue.
    static func halves() -> CGImage {
        let c = CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: 60, height: 80))
        c.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        c.fill(CGRect(x: 60, y: 0, width: 60, height: 80))
        return c.makeImage()!
    }

    @Test("A quarter turn right puts the left of the picture at the top")
    func rotateRight() throws {
        let turned = try #require(ImageEditRenderer.rotate(Self.halves(), turns: 1))
        #expect(turned.width == 80 && turned.height == 120)
        #expect(ComparisonTests.near(ComparisonTests.pixel(turned, 40, 10), (255, 0, 0)))
        #expect(ComparisonTests.near(ComparisonTests.pixel(turned, 40, 110), (0, 0, 255)))
    }

    @Test("A quarter turn left puts the left of the picture at the bottom; a half turn swaps the sides")
    func rotateLeftAndHalf() throws {
        let left = try #require(ImageEditRenderer.rotate(Self.halves(), turns: -1))
        #expect(ComparisonTests.near(ComparisonTests.pixel(left, 40, 110), (255, 0, 0)))
        let half = try #require(ImageEditRenderer.rotate(Self.halves(), turns: 2))
        #expect(half.width == 120 && half.height == 80)
        #expect(ComparisonTests.near(ComparisonTests.pixel(half, 10, 40), (0, 0, 255)))
    }

    @Test("A crop keeps exactly the part chosen")
    func crop() throws {
        let cropped = try #require(ImageEditRenderer.apply(Self.halves(), turns: 0, crop: CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)))
        #expect(cropped.width == 60 && cropped.height == 40)
        #expect(ComparisonTests.near(ComparisonTests.pixel(cropped, 30, 20), (0, 0, 255)))
        let whole = try #require(ImageEditRenderer.apply(Self.halves(), turns: 0, crop: CGRect(x: 0, y: 0, width: 1, height: 1)))
        #expect(whole.width == 120 && whole.height == 80)
    }

    @Test("A turned and cropped photo is signed as a copy that names its source by hash only")
    func signedRotateCropCopy() async throws {
        let dir = try Fixtures.tempDirectory()
        let store = try EvidenceStore(root: dir.appendingPathComponent("store"))
        let ingestor = EvidenceIngestor(store: store, signer: ProvenanceSigner(identity: try SigningIdentity.ephemeral(), timestampAuthority: nil))
        let raw = dir.appendingPathComponent("capture.jpg")
        try Fixtures.image(type: .jpeg, at: raw)
        let source = try await ingestor.ingest(
            unsignedFile: raw, kind: .photo, format: .jpeg,
            context: CaptureContext(capturedAt: Date(), location: nil, deviceModel: "SecretPhone1,1",
                                    systemVersion: "1", appVersion: "0.1", captureSettings: ["camera": "Back"])
        )
        let sourceBytes = try Data(contentsOf: store.mediaURL(for: source))
        let picture = try #require(ImageEditRenderer.renderPhoto(at: store.mediaURL(for: source), turns: 1,
                                                                  crop: CGRect(x: 0, y: 0, width: 1, height: 0.5)))
        let rendered = dir.appendingPathComponent("rendered.jpg")
        try ComparisonRenderer.writeJPEG(picture, to: rendered)
        let copy = try await ingestor.ingestDerived(
            unsignedFile: rendered, format: .jpeg, source: source, edit: "Rotated 90° right", regions: 0, appVersion: "0.1",
            method: ManifestFactory.DerivedMethod.rotateCrop
        )
        #expect(copy.kind == .photo)
        #expect(copy.derivedFrom?.sourceSHA256 == source.sha256)
        #expect(copy.derivedFrom?.edit == "Rotated 90° right")
        #expect(copy.sequence == nil)
        let report = try ProvenanceVerifier.verify(fileAt: store.mediaURL(for: copy), mimeType: copy.mimeType)
        #expect(report.state == .valid)
        #expect(report.rawJSON.contains(ManifestFactory.DerivedMethod.rotateCrop))
        #expect(!report.rawJSON.contains("SecretPhone1,1"))
        // The signed original is byte for byte what it was.
        #expect(try Data(contentsOf: store.mediaURL(for: source)) == sourceBytes)
    }

    @Test("A frame saved from a video is a signed photo copy of that frame")
    func signedFrameCopy() async throws {
        let dir = try Fixtures.tempDirectory()
        let store = try EvidenceStore(root: dir.appendingPathComponent("store"))
        let ingestor = EvidenceIngestor(store: store, signer: ProvenanceSigner(identity: try SigningIdentity.ephemeral(), timestampAuthority: nil))
        let movie = dir.appendingPathComponent("capture.mov")
        try await Fixtures.mov(at: movie)
        let source = try await ingestor.ingest(
            unsignedFile: movie, kind: .video, format: .quickTime,
            context: CaptureContext(capturedAt: Date(), location: nil, deviceModel: "SecretPhone1,1",
                                    systemVersion: "1", appVersion: "0.1", duration: 10.0 / 30, captureSettings: [:])
        )
        let frame = try #require(await MediaStill.videoFrame(at: store.mediaURL(for: source), seconds: 5.0 / 30, maxPixel: 4096))
        #expect(frame.width == 64 && frame.height == 64)
        let rendered = dir.appendingPathComponent("frame.jpg")
        try ComparisonRenderer.writeJPEG(frame, to: rendered)
        let copy = try await ingestor.ingestDerived(
            unsignedFile: rendered, format: .jpeg, source: source, edit: "Frame 5 at 00:00.05", regions: 0, appVersion: "0.1",
            method: ManifestFactory.DerivedMethod.frame, details: ["frame_index": "5", "frame_time_s": "0.1667"], kind: .photo
        )
        #expect(copy.kind == .photo)
        #expect(copy.duration == nil)
        #expect(copy.derivedFrom?.sourceSHA256 == source.sha256)
        let report = try ProvenanceVerifier.verify(fileAt: store.mediaURL(for: copy), mimeType: copy.mimeType)
        #expect(report.state == .valid)
        #expect(report.rawJSON.contains("frame_index"))
    }
}
