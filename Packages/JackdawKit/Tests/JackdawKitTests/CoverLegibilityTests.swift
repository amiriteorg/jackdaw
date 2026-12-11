import CoreGraphics
import Foundation
import Testing
@testable import JackdawKit

/// Covering a line of text with blur or pixelate must leave too few blocks to draw a
/// letter: a cover over a tight text box (as text detection returns it) once kept six rows
/// of blocks across the line, and a number plate stayed readable through it.
@Suite("Cover legibility")
struct CoverLegibilityTests {
    /// A grey image with a striped strip (the "text line") at the given box, in pixels.
    func picture(width: Int, height: Int, line: CGRect) -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let p = context.data!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width {
                let inside = line.contains(CGPoint(x: x, y: y))
                // Glyph-like detail: dark strokes every few pixels, varying down the line.
                let v: UInt8 = inside ? (((x / 5 + y / 7) % 3 == 0) ? 15 : 240) : 120
                let i = y * context.bytesPerRow + x * 4
                p[i] = v; p[i + 1] = v; p[i + 2] = v
            }
        }
        return context.makeImage()!
    }

    func gray(_ image: CGImage) -> (data: [UInt8], rowBytes: Int) {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let count = context.bytesPerRow * image.height
        return (Array(UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self), count: count)), context.bytesPerRow)
    }

    /// Distinct flat runs down one column of the covered line.
    func rows(in p: (data: [UInt8], rowBytes: Int), x: Int, ys: Range<Int>) -> Int {
        var runs = 0, last = -1
        for y in ys {
            let v = Int(p.data[y * p.rowBytes + x * 4])
            if v != last { runs += 1; last = v }
        }
        return runs
    }

    @Test("A covered line of text keeps at most two rows of blocks, at any resolution",
          arguments: [1, 3])
    func fewRows(scale: Int) throws {
        // A plate-sized line in a 1600 x 1200 photo (or the same photo at 3x): 360 x 70 px.
        let w = 1600 * scale, h = 1200 * scale
        let line = CGRect(x: 620 * scale, y: 565 * scale, width: 360 * scale, height: 70 * scale)
        let region = CGRect(x: line.minX / CGFloat(w), y: line.minY / CGFloat(h),
                            width: line.width / CGFloat(w), height: line.height / CGFloat(h))
        let covered = gray(try #require(CoverRenderer.covering(picture(width: w, height: h, line: line),
                                                               regions: [region], style: .pixelate)))
        for x in stride(from: Int(line.minX) + 2, to: Int(line.maxX) - 2, by: 9 * scale) {
            let n = rows(in: covered, x: x, ys: Int(line.minY)..<Int(line.maxY))
            #expect(n <= 2, "column \(x): \(n) rows of blocks at \(scale)x")
        }
    }

    @Test("Blocks scale with the photo, so the preview shows what is saved")
    func sameAtAnyResolution() {
        let small = CoverRenderer.blockSize(region: CGSize(width: 120, height: 23), image: CGSize(width: 2400, height: 1800))
        let large = CoverRenderer.blockSize(region: CGSize(width: 360, height: 70), image: CGSize(width: 7200, height: 5400))
        // Within a pixel of rounding, the large block is three times the small one.
        #expect(abs(Double(large) - 3 * Double(small)) <= 3, "\(small) vs \(large)")
    }
}
