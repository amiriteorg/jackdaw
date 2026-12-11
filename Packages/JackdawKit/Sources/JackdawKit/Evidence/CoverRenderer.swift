import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Renders a photo with areas covered, as a fresh JPEG that carries no metadata from the
/// source (no EXIF, GPS, maker notes or embedded previews).
///
/// An ordinary blur or mosaic can sometimes be undone: a blur can be partly sharpened back,
/// and small mosaics of text can be matched against rendered guesses. So `blur` and
/// `pixelate` are built only from a coarse grid of block averages, each shifted by random
/// noise; the detail inside a block is gone, not hidden. A block is half the area's short
/// side, so a covered line of text keeps at most two rows of blocks, too few to draw a
/// letter, and never smaller than a fiftieth of the photo's short side, so the editor's
/// smaller preview shows the same blocks as the saved copy. `black` keeps nothing at all.
public enum CoverRenderer {
    public enum Style: String, CaseIterable, Sendable {
        case black, blur, pixelate

        /// How the edit reads in the copy's record: "covered", "blurred", "pixelated".
        public var pastTense: String {
            switch self {
            case .black: "covered"
            case .blur: "blurred"
            case .pixelate: "pixelated"
            }
        }
    }

    public enum RenderError: Error, LocalizedError {
        case unreadable, cannotWrite
        public var errorDescription: String? {
            switch self {
            case .unreadable: "The photo could not be read."
            case .cannotWrite: "The copy could not be written."
            }
        }
    }

    /// Blocks across an area's short side.
    static let blocksAcross = 2
    /// The smallest block, as a share of the photo's short side.
    static let minimumShare = 50
    /// Largest random shift, in 8-bit levels, added to each block.
    static let noise = 10

    /// Side of one block, in pixels, for an area of `region` pixels in an image of `image` pixels.
    static func blockSize(region: CGSize, image: CGSize) -> Int {
        let fromArea = (Double(min(region.width, region.height)) / Double(blocksAcross)).rounded(.up)
        let fromPhoto = (Double(min(image.width, image.height)) / Double(minimumShare)).rounded(.up)
        return max(2, Int(fromArea), Int(fromPhoto))
    }

    /// `regions` are normalized to the upright image, origin top-left.
    public static func render(source: URL, regions: [CGRect], style: Style = .black, to destination: URL) throws {
        guard let src = CGImageSourceCreateWithURL(source as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { throw RenderError.unreadable }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let longest = max(props?[kCGImagePropertyPixelWidth] as? Int ?? 4096, props?[kCGImagePropertyPixelHeight] as? Int ?? 4096)
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longest
        ] as CFDictionary) else { throw RenderError.unreadable }
        guard let flat = covering(image, regions: regions, style: style),
              let dest = CGImageDestinationCreateWithURL(destination as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw RenderError.cannotWrite }
        CGImageDestinationAddImage(dest, flat, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw RenderError.cannotWrite }
    }

    /// `image` with `regions` covered; also used for the editor's preview, so what is shown
    /// is what is saved.
    public static func covering(_ image: CGImage, regions: [CGRect], style: Style) -> CGImage? {
        let width = image.width, height = image.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = context.data
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = Pixels(base: data.assumingMemoryBound(to: UInt8.self), width: width, height: height, rowBytes: context.bytesPerRow)
        var random = SystemRandomNumberGenerator()
        for r in regions {
            // Grow outward to whole pixels so no partly covered edge pixel survives. Memory
            // rows run top to bottom, like the normalized regions.
            let x0 = max(0, Int((r.minX * CGFloat(width)).rounded(.down))), x1 = min(width, Int((r.maxX * CGFloat(width)).rounded(.up)))
            let y0 = max(0, Int((r.minY * CGFloat(height)).rounded(.down))), y1 = min(height, Int((r.maxY * CGFloat(height)).rounded(.up)))
            guard x1 > x0, y1 > y0 else { continue }
            switch style {
            case .black: pixels.fill(x0..<x1, y0..<y1)
            case .blur, .pixelate: pixels.mosaic(x0..<x1, y0..<y1, smooth: style == .blur, using: &random)
            }
        }
        return context.makeImage()
    }

    /// An RGBX 8-bit bitmap, top row first.
    struct Pixels {
        let base: UnsafeMutablePointer<UInt8>
        let width: Int, height: Int, rowBytes: Int

        func fill(_ xs: Range<Int>, _ ys: Range<Int>) {
            for y in ys {
                let row = base + y * rowBytes
                for x in xs { row[x * 4] = 0; row[x * 4 + 1] = 0; row[x * 4 + 2] = 0 }
            }
        }

        /// Replaces the area with its coarse block averages plus noise: flat blocks, or
        /// blended smoothly between block centres for a blur.
        func mosaic(_ xs: Range<Int>, _ ys: Range<Int>, smooth: Bool, using random: inout SystemRandomNumberGenerator) {
            let block = CoverRenderer.blockSize(region: CGSize(width: xs.count, height: ys.count), image: CGSize(width: width, height: height))
            let cols = (xs.count + block - 1) / block, rows = (ys.count + block - 1) / block
            var grid = [Double](repeating: 0, count: cols * rows * 3)
            for by in 0..<rows {
                for bx in 0..<cols {
                    var sum = (0.0, 0.0, 0.0), n = 0.0
                    for y in (ys.lowerBound + by * block)..<min(ys.upperBound, ys.lowerBound + (by + 1) * block) {
                        let row = base + y * rowBytes
                        for x in (xs.lowerBound + bx * block)..<min(xs.upperBound, xs.lowerBound + (bx + 1) * block) {
                            sum.0 += Double(row[x * 4]); sum.1 += Double(row[x * 4 + 1]); sum.2 += Double(row[x * 4 + 2]); n += 1
                        }
                    }
                    let i = (by * cols + bx) * 3
                    let means = [sum.0 / n, sum.1 / n, sum.2 / n]
                    for c in 0..<3 {
                        grid[i + c] = means[c] + Double(Int.random(in: -CoverRenderer.noise...CoverRenderer.noise, using: &random))
                    }
                }
            }
            func cell(_ bx: Int, _ by: Int, _ c: Int) -> Double {
                grid[(min(max(by, 0), rows - 1) * cols + min(max(bx, 0), cols - 1)) * 3 + c]
            }
            for y in ys {
                let row = base + y * rowBytes
                let fy = (Double(y - ys.lowerBound) + 0.5) / Double(block) - 0.5
                for x in xs {
                    let fx = (Double(x - xs.lowerBound) + 0.5) / Double(block) - 0.5
                    for c in 0..<3 {
                        let value: Double
                        if smooth {
                            let bx = Int(fx.rounded(.down)), by = Int(fy.rounded(.down))
                            let tx = fx - Double(bx), ty = fy - Double(by)
                            let top = cell(bx, by, c) * (1 - tx) + cell(bx + 1, by, c) * tx
                            let bottom = cell(bx, by + 1, c) * (1 - tx) + cell(bx + 1, by + 1, c) * tx
                            value = top * (1 - ty) + bottom * ty
                        } else {
                            value = cell((x - xs.lowerBound) / block, (y - ys.lowerBound) / block, c)
                        }
                        row[x * 4 + c] = UInt8(max(0, min(255, value.rounded())))
                    }
                }
            }
        }
    }
}
