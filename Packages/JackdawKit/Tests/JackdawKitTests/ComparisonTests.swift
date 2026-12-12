import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import JackdawKit

@Suite("Comparison images")
struct ComparisonTests {
    /// A flat image of one colour.
    static func flat(_ r: UInt8, _ g: UInt8, _ b: UInt8, width: Int = 120, height: Int = 80) -> CGImage {
        let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.setFillColor(CGColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return c.makeImage()!
    }

    /// The RGB of the pixel at `x`, `y` counted from the top left.
    static func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> (Int, Int, Int) {
        let c = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let p = c.data!.assumingMemoryBound(to: UInt8.self) + (y * image.width + x) * 4
        return (Int(p[0]), Int(p[1]), Int(p[2]))
    }

    static func near(_ a: (Int, Int, Int), _ b: (Int, Int, Int), _ tolerance: Int = 3) -> Bool {
        abs(a.0 - b.0) <= tolerance && abs(a.1 - b.1) <= tolerance && abs(a.2 - b.2) <= tolerance
    }

    @Test("The difference of two equal pictures is black, and of two different ones is their gap")
    func difference() throws {
        let a = Self.flat(200, 100, 50), same = Self.flat(200, 100, 50), other = Self.flat(150, 100, 90)
        let none = try #require(ComparisonRenderer.compose(a, same, mode: .difference))
        #expect(Self.near(Self.pixel(none, 60, 40), (0, 0, 0)))
        let gap = try #require(ComparisonRenderer.compose(a, other, mode: .difference))
        #expect(Self.near(Self.pixel(gap, 60, 40), (50, 0, 40)))
    }

    @Test("A wipe shows A left of the seam and B right of it")
    func wipe() throws {
        let a = Self.flat(255, 0, 0), b = Self.flat(0, 0, 255)
        let image = try #require(ComparisonRenderer.compose(a, b, mode: .wipe(position: 0.25)))
        #expect(image.width == 120 && image.height == 80)
        #expect(Self.near(Self.pixel(image, 10, 40), (255, 0, 0)))
        #expect(Self.near(Self.pixel(image, 100, 40), (0, 0, 255)))
        #expect(Self.near(Self.pixel(image, 30, 40), (255, 255, 255)), "no seam at 25 %")
    }

    @Test("An onion skin blends B over A at the chosen opacity")
    func onion() throws {
        let image = try #require(ComparisonRenderer.compose(Self.flat(0, 0, 0), Self.flat(200, 200, 200), mode: .onion(opacity: 0.5)))
        let (r, g, b) = Self.pixel(image, 60, 40)
        #expect((90...110).contains(r) && (90...110).contains(g) && (90...110).contains(b))
    }

    @Test("Side by side puts both at one height; B of another shape is fitted, not stretched")
    func sideBySide() throws {
        let a = Self.flat(255, 0, 0, width: 120, height: 80), b = Self.flat(0, 255, 0, width: 40, height: 80)
        let image = try #require(ComparisonRenderer.compose(a, b, mode: .sideBySide))
        #expect(image.height == 80)
        #expect(image.width == 120 + 1 + 40)
        #expect(Self.near(Self.pixel(image, 5, 5), (255, 0, 0)))
        #expect(Self.near(Self.pixel(image, 150, 5), (0, 255, 0)))

        // In a shared frame, a narrower B is letterboxed inside A's shape.
        let wipe = try #require(ComparisonRenderer.compose(a, b, mode: .wipe(position: 0)))
        #expect(Self.near(Self.pixel(wipe, 60, 40), (0, 255, 0)))
        #expect(Self.near(Self.pixel(wipe, 110, 40), (0, 0, 0)))
    }

    @Test("Big pictures are scaled to the size limit")
    func limit() throws {
        let a = Self.flat(10, 10, 10, width: 400, height: 200)
        let image = try #require(ComparisonRenderer.compose(a, a, mode: .difference, maxPixel: 100))
        #expect(image.width == 100 && image.height == 50)
    }

    @Test("The caption band sits under the picture and the saved JPEG carries no metadata")
    func captionAndFile() throws {
        let picture = try #require(ComparisonRenderer.compose(Self.flat(255, 255, 255, width: 1400, height: 800),
                                                              Self.flat(255, 255, 255, width: 1400, height: 800), mode: .sideBySide))
        let captioned = try #require(ComparisonRenderer.captioned(picture, lines: ["Comparison image, not a capture", "A …", "B …"]))
        #expect(captioned.width == picture.width)
        #expect(captioned.height > picture.height)
        #expect(Self.near(Self.pixel(captioned, 2, 2), (255, 255, 255)), "the picture should be on top")
        #expect(Self.pixel(captioned, 2, captioned.height - 2).0 < 30, "the band should be dark, at the bottom")

        let url = try Fixtures.tempDirectory().appendingPathComponent("comparison.jpg")
        try ComparisonRenderer.writeJPEG(captioned, to: url)
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyGPSDictionary] == nil)
        #expect(properties[kCGImagePropertyTIFFDictionary] == nil)
    }

    @Test("A comparison drawn from a video is signed as a photo copy with no length")
    func copyOfAVideoIsAPhoto() async throws {
        let dir = try Fixtures.tempDirectory()
        let store = try EvidenceStore(root: dir.appendingPathComponent("store"))
        let ingestor = EvidenceIngestor(store: store, signer: ProvenanceSigner(identity: try SigningIdentity.ephemeral(), timestampAuthority: nil))
        let movie = dir.appendingPathComponent("clip.mov")
        try await Fixtures.mov(at: movie)
        let video = try await ingestor.ingest(
            unsignedFile: movie, kind: .video, format: .quickTime,
            context: CaptureContext(capturedAt: Date(), deviceModel: "Test", systemVersion: "1", appVersion: "0.1", duration: 0.33)
        )
        let frame = try #require(await MediaStill.videoFrame(at: store.mediaURL(for: video), seconds: 0.1, maxPixel: 64))
        let picture = try #require(ComparisonRenderer.compose(frame, frame, mode: .sideBySide))
        let rendered = dir.appendingPathComponent("comparison.jpg")
        try ComparisonRenderer.writeJPEG(picture, to: rendered)
        let copy = try await ingestor.ingestDerived(
            unsignedFile: rendered, format: .jpeg, source: video, edit: "Comparison", regions: 0, appVersion: "0.1",
            method: ManifestFactory.DerivedMethod.comparison, details: ["compared_with_sha256": video.sha256], kind: .photo
        )
        #expect(copy.kind == .photo)
        #expect(copy.duration == nil)
        #expect(copy.derivedFrom?.sourceSHA256 == video.sha256)
        let report = try ProvenanceVerifier.verify(fileAt: store.mediaURL(for: copy), mimeType: copy.mimeType)
        #expect(report.isIntact)
        #expect(report.rawJSON.contains("compared_with_sha256"))
        #expect(report.rawJSON.contains(ManifestFactory.DerivedMethod.comparison))
    }
}
