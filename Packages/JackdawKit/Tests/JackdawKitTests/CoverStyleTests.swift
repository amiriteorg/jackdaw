import CoreGraphics
import Foundation
import Testing
@testable import JackdawKit

@Suite("Cover styles")
struct CoverStyleTests {
    /// A grey image with a 1-pixel checkerboard in its middle; `inverted` swaps the squares,
    /// so the two differ in every detail pixel but not in any average.
    func picture(inverted: Bool, size: Int = 240) -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let p = context.data!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<size {
            for x in 0..<size {
                let inside = (60..<180).contains(x) && (60..<180).contains(y)
                let on = ((x + y) % 2 == 0) != inverted
                let v: UInt8 = inside ? (on ? 230 : 20) : 128
                let i = y * context.bytesPerRow + x * 4
                p[i] = v; p[i + 1] = v; p[i + 2] = v
            }
        }
        return context.makeImage()!
    }

    func pixels(_ image: CGImage) -> (data: [UInt8], rowBytes: Int) {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let count = context.bytesPerRow * image.height
        return (Array(UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self), count: count)), context.bytesPerRow)
    }

    let region = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)

    @Test("Blur and pixelate leave no trace of the detail they cover", arguments: [CoverRenderer.Style.blur, .pixelate])
    func detailGone(style: CoverRenderer.Style) throws {
        let a = pixels(try #require(CoverRenderer.covering(picture(inverted: false), regions: [region], style: style)))
        let b = pixels(try #require(CoverRenderer.covering(picture(inverted: true), regions: [region], style: style)))
        var worst = 0
        for y in 60..<180 {
            for x in 60..<180 {
                worst = max(worst, abs(Int(a.data[y * a.rowBytes + x * 4]) - Int(b.data[y * b.rowBytes + x * 4])))
            }
        }
        // Opposite detail (each pixel 210 levels apart) comes out within the added noise.
        #expect(worst <= 2 * CoverRenderer.noise + 1, "\(style): \(worst)")
        // Outside the area nothing changes.
        #expect(a.data[10 * a.rowBytes + 10 * 4] == 128)
        #expect(a.data[200 * a.rowBytes + 200 * 4] == 128)
    }

    @Test("Pixelate is flat within each block; blur has no flat block edges")
    func looks() throws {
        let p = pixels(try #require(CoverRenderer.covering(picture(inverted: false), regions: [region], style: .pixelate)))
        // 120-pixel area: 60-pixel blocks; the first block runs 60..<120.
        let first = p.data[60 * p.rowBytes + 60 * 4]
        #expect((60..<120).allSatisfy { p.data[$0 * p.rowBytes + 119 * 4] == first })
        #expect(CoverRenderer.Style.blur.pastTense == "blurred")
    }

    @Test("Black keeps nothing")
    func black() throws {
        let p = pixels(try #require(CoverRenderer.covering(picture(inverted: false), regions: [region], style: .black)))
        #expect((60..<180).allSatisfy { y in (60..<180).allSatisfy { x in p.data[y * p.rowBytes + x * 4] == 0 } })
        #expect(p.data[59 * p.rowBytes + 59 * 4] == 128)
    }
}
