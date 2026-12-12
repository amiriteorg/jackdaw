import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Draws two pictures (photos, or frames from video) into one comparison image: side by side,
/// a wipe, an onion skin or their difference, with a caption band that says plainly what it
/// is. The result is a new picture, never a capture: the app signs it as a copy that names
/// both originals by SHA-256 only, and carries none of their metadata.
public enum ComparisonRenderer {
    public enum Mode: Hashable, Sendable {
        case sideBySide
        /// A on the left of `position` (0…1 across), B on the right.
        case wipe(position: Double)
        /// A with B over it at `opacity` (0…1).
        case onion(opacity: Double)
        /// The absolute difference of each pixel: black where they match.
        case difference

        /// How the mode reads in the copy's record and caption.
        public var description: String {
            switch self {
            case .sideBySide: "side by side"
            case .wipe(let p): "wipe, A left of \(Int((p * 100).rounded())) %, B right"
            case .onion(let o): "onion skin, B over A at \(Int((o * 100).rounded())) %"
            case .difference: "difference (black where A and B match)"
            }
        }

        /// Short form for a record's details: "wipe 50%".
        public var detail: String {
            switch self {
            case .sideBySide: "side_by_side"
            case .wipe(let p): "wipe \(Int((p * 100).rounded()))%"
            case .onion(let o): "onion \(Int((o * 100).rounded()))%"
            case .difference: "difference"
            }
        }
    }

    public enum RenderError: Error, LocalizedError {
        case cannotDraw, cannotWrite
        public var errorDescription: String? {
            switch self {
            case .cannotDraw: "The comparison couldn't be drawn."
            case .cannotWrite: "The comparison couldn't be saved."
            }
        }
    }

    /// The longest side of the picture part, in pixels.
    public static let maxPixel = 2400

    /// The two pictures composed by `mode`. For a wipe, onion skin or difference both share
    /// one frame the shape of A, B fitted inside it, as the comparison screen shows them.
    public static func compose(_ a: CGImage, _ b: CGImage, mode: Mode, maxPixel: Int = maxPixel) -> CGImage? {
        switch mode {
        case .sideBySide:
            let height = Double(min(maxPixel / 2, max(a.height, b.height)))
            let wa = (Double(a.width) / Double(a.height) * height).rounded(), wb = (Double(b.width) / Double(b.height) * height).rounded()
            let gap = (height / 100).rounded(.up)
            guard let c = canvas(width: Int(wa + gap + wb), height: Int(height)) else { return nil }
            c.draw(a, in: CGRect(x: 0, y: 0, width: wa, height: height))
            c.draw(b, in: CGRect(x: wa + gap, y: 0, width: wb, height: height))
            return c.makeImage()
        case .wipe, .onion, .difference:
            let scale = min(1, Double(maxPixel) / Double(max(a.width, a.height)))
            let width = (Double(a.width) * scale).rounded(), height = (Double(a.height) * scale).rounded()
            guard let c = canvas(width: Int(width), height: Int(height)) else { return nil }
            let frame = CGRect(x: 0, y: 0, width: width, height: height)
            let fitted = fit(CGSize(width: b.width, height: b.height), in: frame)
            c.draw(a, in: frame)
            switch mode {
            case .wipe(let position):
                let x = (width * min(1, max(0, position))).rounded()
                c.saveGState()
                c.clip(to: CGRect(x: x, y: 0, width: width - x, height: height))
                c.setFillColor(CGColor(gray: 0, alpha: 1))
                c.fill(frame)
                c.draw(b, in: fitted)
                c.restoreGState()
                // The seam, so nobody takes the two halves for one picture.
                c.setFillColor(CGColor(gray: 1, alpha: 1))
                c.fill(CGRect(x: x - max(1, width / 800), y: 0, width: max(2, width / 400), height: height))
            case .onion(let opacity):
                c.setAlpha(min(1, max(0, opacity)))
                c.draw(b, in: fitted)
            case .difference:
                c.setBlendMode(.difference)
                c.draw(b, in: fitted)
            case .sideBySide:
                break
            }
            return c.makeImage()
        }
    }

    /// `picture` with a caption band under it: one line per entry of `lines`, the first in bold.
    public static func captioned(_ picture: CGImage, lines: [String]) -> CGImage? {
        let width = Double(picture.width)
        let size = max(14, (width / 70).rounded())
        let lineHeight = (size * 1.45).rounded()
        let padding = (size * 1.1).rounded()
        let band = padding * 2 + lineHeight * Double(lines.count)
        let height = Double(picture.height) + band
        guard let c = canvas(width: picture.width, height: Int(height)) else { return nil }
        c.setFillColor(CGColor(red: 0.04, green: 0.05, blue: 0.06, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: width, height: band))
        c.draw(picture, in: CGRect(x: 0, y: band, width: width, height: Double(picture.height)))
        for (index, line) in lines.enumerated() {
            let font = CTFontCreateUIFontForLanguage(index == 0 ? .emphasizedSystem : .system, size, nil)!
            let attributed = NSAttributedString(string: line, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: index == 0 ? 0.96 : 0.82, alpha: 1),
            ])
            let ctLine = CTLineCreateWithAttributedString(attributed)
            // Core Graphics counts up from the bottom: the first line sits highest in the band.
            c.textPosition = CGPoint(x: padding, y: band - padding - lineHeight * Double(index + 1) + size * 0.35)
            CTLineDraw(ctLine, c)
        }
        return c.makeImage()
    }

    /// Writes `image` as a JPEG holding nothing but the pixels: no EXIF, GPS or previews.
    public static func writeJPEG(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw RenderError.cannotWrite }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw RenderError.cannotWrite }
    }

    /// `size` scaled to fit inside `frame`, centred.
    public static func fit(_ size: CGSize, in frame: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return frame }
        let scale = min(frame.width / size.width, frame.height / size.height)
        let w = size.width * scale, h = size.height * scale
        return CGRect(x: frame.midX - w / 2, y: frame.midY - h / 2, width: w, height: h)
    }

    private static func canvas(width: Int, height: Int) -> CGContext? {
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.setFillColor(CGColor(gray: 0, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: width, height: height))
        c.interpolationQuality = .high
        return c
    }
}

extension ManifestFactory.DerivedMethod {
    /// A comparison image: two signed pictures drawn into one new image.
    public static let comparison = "two signed pictures drawn into one new image; source metadata not carried over"
}
