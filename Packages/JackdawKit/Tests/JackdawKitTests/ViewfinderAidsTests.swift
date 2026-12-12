import CoreGraphics
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import JackdawCore
@testable import JackdawKit

@Suite("Viewfinder aids")
struct ViewfinderAidsTests {
    // MARK: False colour

    @Test("Each luma value falls in the band it is read by")
    func bandEdges() {
        #expect(LumaBand.of(0) == .clippedShadows)
        #expect(LumaBand.of(5) == .clippedShadows)
        #expect(LumaBand.of(6) == .nearShadows)
        #expect(LumaBand.of(18) == .nearShadows)
        #expect(LumaBand.of(19) == .other)
        #expect(LumaBand.of(107) == .other)
        #expect(LumaBand.of(108) == .midGrey)
        #expect(LumaBand.of(118) == .midGrey)
        #expect(LumaBand.of(128) == .midGrey)
        #expect(LumaBand.of(129) == .other)
        #expect(LumaBand.of(235) == .other)
        #expect(LumaBand.of(236) == .nearHighlights)
        #expect(LumaBand.of(249) == .nearHighlights)
        #expect(LumaBand.of(250) == .clippedHighlights)
        #expect(LumaBand.of(255) == .clippedHighlights)
    }

    @Test("The bands don't overlap, and clipping matches the histogram's thresholds")
    func bandsAreDisjoint() {
        var seen = [LumaBand?](repeating: nil, count: 256)
        for band in LumaBand.allCases {
            guard let range = band.range else { continue }
            for v in range {
                #expect(seen[Int(v)] == nil, "\(v) is in two bands")
                seen[Int(v)] = band
            }
        }
        // FrameAnalysis.histogram counts v >= 250 as clipped white and v <= 5 as clipped black.
        #expect(LumaBand.clippedHighlights.range == 250...255)
        #expect(LumaBand.clippedShadows.range == 0...5)
        // Zebras start at 245 by default: inside the near-white band.
        #expect(LumaBand.of(245) == .nearHighlights)
    }

    @Test("A frame of four flat quarters maps each quarter to its band")
    func gridOfQuarters() {
        // 8 × 8 frame, rows padded to 10 bytes: top-left black, top-right mid grey,
        // bottom-left near white, bottom-right white.
        let width = 8, height = 8, rowBytes = 10
        var pixels = [UInt8](repeating: 77, count: rowBytes * height)
        for y in 0..<height {
            for x in 0..<width {
                let value: UInt8 = switch (x < 4, y < 4) {
                case (true, true): 2
                case (false, true): 118
                case (true, false): 240
                case (false, false): 255
                }
                pixels[y * rowBytes + x] = value
            }
        }
        let grid = pixels.withUnsafeBytes {
            FrameAnalysis.falseColour(luma: $0, width: width, height: height, rowBytes: rowBytes, columns: 2, rows: 2)
        }
        #expect(grid == [LumaBand.clippedShadows, .midGrey, .nearHighlights, .clippedHighlights].map(\.rawValue))
    }

    @Test("A buffer too small for its size gives no grid")
    func shortBuffer() {
        let pixels = [UInt8](repeating: 0, count: 10)
        let grid = pixels.withUnsafeBytes {
            FrameAnalysis.falseColour(luma: $0, width: 8, height: 8, rowBytes: 8, columns: 2, rows: 2)
        }
        #expect(grid.isEmpty)
    }

    // MARK: Frame guides

    @Test("Guides fit inside the picture at their own shape, centred")
    func guidesFit() throws {
        // A 3:4 photo letterboxed in a 390 × 700 viewfinder.
        let picture = FrameAnalysis.shown(frameWidth: 3, frameHeight: 4, in: 390, 700)
        for guide in FrameGuide.allCases where guide != .none {
            let rect = try #require(guide.rect(in: picture, landscape: false))
            let aspect = try #require(guide.aspect)
            #expect(abs(rect.width / rect.height - aspect) < 0.001, "\(guide)")
            #expect(picture.insetBy(dx: -0.001, dy: -0.001).contains(rect), "\(guide) leaves the picture")
            #expect(abs(rect.midX - picture.midX) < 0.001 && abs(rect.midY - picture.midY) < 0.001)
            // The guide touches the picture on two sides: the largest that fits.
            #expect(abs(rect.width - picture.width) < 0.001 || abs(rect.height - picture.height) < 0.001)
        }
        #expect(FrameGuide.none.rect(in: picture, landscape: false) == nil)
        // 9:16 is taller than 3:4, so it spans the picture's height.
        let story = try #require(FrameGuide.story.rect(in: picture, landscape: false))
        #expect(abs(story.height - picture.height) < 0.001)
        // 2.39:1 is a band across the full width.
        let scope = try #require(FrameGuide.scope.rect(in: picture, landscape: false))
        #expect(abs(scope.width - picture.width) < 0.001)
    }

    @Test("Held on its side, the guide turns with the picture")
    func guidesTurn() throws {
        let picture = CGRect(x: 0, y: 50, width: 300, height: 400)
        let scope = try #require(FrameGuide.scope.rect(in: picture, landscape: true))
        // On screen the wide band now runs up the screen: 1 : 2.39.
        #expect(abs(scope.height / scope.width - 2.39) < 0.001)
        #expect(abs(scope.height - picture.height) < 0.001)
        let square = try #require(FrameGuide.square.rect(in: picture, landscape: true))
        #expect(square.width == square.height && square.width == 300)
    }

    // MARK: Re-take overlay

    @Test("The earlier photo turns with the phone and fits the picture")
    func overlayGeometry() {
        #expect(FrameAnalysis.quarterTurns(captureAngle: 90) == 0)
        #expect(FrameAnalysis.quarterTurns(captureAngle: 0) == 1)
        #expect(FrameAnalysis.quarterTurns(captureAngle: 180) == 3)
        #expect(FrameAnalysis.quarterTurns(captureAngle: 270) == 2)

        let picture = CGRect(x: 0, y: 100, width: 300, height: 400)
        // A portrait photo held in portrait fills the picture.
        #expect(FrameAnalysis.overlayFrame(imageWidth: 3024, imageHeight: 4032, quarterTurns: 0, in: picture) == picture)
        // A landscape photo, phone on its side: drawn 400 × 300 and turned, it fills it too.
        let turned = FrameAnalysis.overlayFrame(imageWidth: 4032, imageHeight: 3024, quarterTurns: 1, in: picture)
        #expect(abs(turned.width - 400) < 0.001 && abs(turned.height - 300) < 0.001)
        #expect(abs(turned.midX - picture.midX) < 0.001 && abs(turned.midY - picture.midY) < 0.001)
        // The same landscape photo with the phone upright is letterboxed, not stretched.
        let upright = FrameAnalysis.overlayFrame(imageWidth: 4032, imageHeight: 3024, quarterTurns: 0, in: picture)
        #expect(abs(upright.width - 300) < 0.001 && abs(upright.height - 225) < 0.001)
    }

    @Test("Edges-only marks the outline of a shape and nothing in flat areas")
    func edgeMap() {
        // A bright square in the middle of a dark 12 × 12 image.
        let w = 12, h = 12
        var grey = [UInt8](repeating: 20, count: w * h)
        for y in 4..<8 { for x in 4..<8 { grey[y * w + x] = 230 } }
        let edges = FrameAnalysis.edges(grey: grey, width: w, height: h)
        #expect(edges.count == w * h)
        #expect(edges[4 * w + 4] == 255, "the square's corner is an edge")
        #expect(edges[5 * w + 3] == 255, "the square's left side is an edge")
        #expect(edges[1 * w + 1] == 0, "flat dark area")
        #expect(edges[5 * w + 5] == 0 && edges[6 * w + 6] == 0, "the flat inside of the square")
        #expect(edges[0] == 0 && edges[w * h - 1] == 0, "border is left empty")
        #expect(FrameAnalysis.edges(grey: [1, 2], width: 1, height: 2).isEmpty)
    }

    // MARK: Lens smudge

    @Test("Checks run at most every ten seconds, hints at most every minute")
    func smudgeThrottle() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        #expect(LensSmudge.checkDue(now: t0, last: nil))
        #expect(!LensSmudge.checkDue(now: t0.addingTimeInterval(9.9), last: t0))
        #expect(LensSmudge.checkDue(now: t0.addingTimeInterval(10), last: t0))

        let clean = LensSmudge.Measurement(score: 0.2, measuredAt: t0)
        let smudged = LensSmudge.Measurement(score: 0.93, measuredAt: t0)
        #expect(!clean.isSmudged && smudged.isSmudged)
        #expect(!LensSmudge.Measurement(score: LensSmudge.threshold, measuredAt: t0).isSmudged, "at the threshold is not above it")
        #expect(!LensSmudge.Measurement(score: .nan, measuredAt: t0).isSmudged)
        #expect(!LensSmudge.hintDue(clean, lastHint: nil))
        #expect(LensSmudge.hintDue(smudged, lastHint: nil))
        #expect(!LensSmudge.hintDue(smudged, lastHint: t0.addingTimeInterval(-30)))
        #expect(LensSmudge.hintDue(smudged, lastHint: t0.addingTimeInterval(-60)))
    }

    @Test("Signed notes carry the score, when and on which lens, and a well-formed hash only")
    func notes() {
        let at = Date(timeIntervalSince1970: 1_765_000_000)
        let hash = String(repeating: "aB", count: 32)
        let notes = ViewfinderNotes.captureSettings(smudge: .init(score: 0.4567, measuredAt: at, lens: "Wide"), retakeOf: hash)
        #expect(notes == [
            "lens_smudge_score": "0.46",
            "lens_smudge_measured_at": at.formatted(.iso8601),
            "lens_smudge_lens": "Wide",
            "retake_of_sha256": hash.lowercased()
        ])
        #expect(ViewfinderNotes.captureSettings(smudge: nil, retakeOf: nil).isEmpty)
        #expect(ViewfinderNotes.captureSettings(smudge: .init(score: .infinity, measuredAt: at), retakeOf: "not a hash").isEmpty)
        #expect(ViewfinderNotes.captureSettings(smudge: .init(score: 1.7, measuredAt: at), retakeOf: nil)["lens_smudge_score"] == "1.00")
    }

    @Test("A re-take's matched capture and the lens check are signed into the photo and read back")
    func signedIntoManifest() throws {
        let dir = try Fixtures.tempDirectory()
        let source = dir.appendingPathComponent("photo.jpg")
        try Fixtures.image(type: .jpeg, at: source)
        let matched = String(repeating: "0123456789abcdef", count: 4)
        let at = Date(timeIntervalSince1970: 1_765_000_000)
        var settings = ["pipeline": "single-exposure JPEG, multi-frame fusion off"]
        settings.merge(ViewfinderNotes.captureSettings(smudge: .init(score: 0.12, measuredAt: at, lens: "Wide"), retakeOf: matched)) { old, _ in old }
        let manifest = try ManifestFactory.manifestJSON(kind: .photo, format: .jpeg, title: "t",
            context: CaptureContext(capturedAt: Date(), deviceModel: "T", systemVersion: "1", appVersion: "0", captureSettings: settings))
        let signed = dir.appendingPathComponent("signed.jpg")
        _ = try ProvenanceSigner(identity: try .ephemeral(), timestampAuthority: nil)
            .sign(source: source, destination: signed, mimeType: "image/jpeg", manifestJSON: manifest)
        let report = try ProvenanceVerifier.verify(fileAt: signed, mimeType: "jpg")
        #expect(report.isIntact)
        #expect(report.signedCaptureSettings["retake_of_sha256"] == matched)
        #expect(report.signedCaptureSettings["lens_smudge_score"] == "0.12")
        #expect(report.signedCaptureSettings["lens_smudge_measured_at"] == at.formatted(.iso8601))
        #expect(report.signedCaptureSettings["lens_smudge_lens"] == "Wide")
        #expect(report.signedCaptureSettings["pipeline"] == "single-exposure JPEG, multi-frame fusion off")
    }
}
