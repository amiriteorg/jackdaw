import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Renders a photo with areas painted over in solid black, as a fresh JPEG that carries no
/// metadata from the source (no EXIF, GPS, maker notes or embedded previews).
///
/// Opaque fill, not blur or pixelation: blurred and pixelated faces and text can sometimes be
/// recovered, black cannot.
public enum CoverRenderer {
    public enum RenderError: Error, LocalizedError {
        case unreadable, cannotWrite
        public var errorDescription: String? {
            switch self {
            case .unreadable: "The photo could not be read."
            case .cannotWrite: "The copy could not be written."
            }
        }
    }

    /// `regions` are normalized to the upright image, origin top-left.
    public static func render(source: URL, regions: [CGRect], to destination: URL) throws {
        guard let src = CGImageSourceCreateWithURL(source as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { throw RenderError.unreadable }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let longest = max(props?[kCGImagePropertyPixelWidth] as? Int ?? 4096, props?[kCGImagePropertyPixelHeight] as? Int ?? 4096)
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longest
        ] as CFDictionary) else { throw RenderError.unreadable }

        let width = image.width, height = image.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw RenderError.cannotWrite }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        let w = CGFloat(width), h = CGFloat(height)
        for r in regions {
            // Grow outward to whole pixels so no partly covered edge pixel survives.
            let rect = CGRect(x: r.minX * w, y: (1 - r.maxY) * h, width: r.width * w, height: r.height * h).integral
            context.fill(rect)
        }
        guard let flat = context.makeImage(),
              let dest = CGImageDestinationCreateWithURL(destination as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw RenderError.cannotWrite }
        CGImageDestinationAddImage(dest, flat, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw RenderError.cannotWrite }
    }
}
