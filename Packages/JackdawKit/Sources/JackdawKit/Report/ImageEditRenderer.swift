import CoreGraphics
import Foundation
import ImageIO
import JackdawCore

/// Draws a turned and cropped photo, or one video frame, as new pixels for a signed copy. The
/// source file is only read; the copy carries none of its metadata.
public enum ImageEditRenderer {
    /// `image` turned `turns` quarter turns clockwise, then cut to `crop` (0…1 of the turned
    /// picture, top left origin).
    public static func apply(_ image: CGImage, turns: Int, crop: CGRect) -> CGImage? {
        let turned = rotate(image, turns: turns)
        guard let turned else { return nil }
        let size = CGSize(width: turned.width, height: turned.height)
        let rect = CropGeometry.pixelRect(normalised: crop, in: size)
        if rect.size == size { return turned }
        return turned.cropping(to: rect)
    }

    /// `image` turned `turns` quarter turns clockwise.
    public static func rotate(_ image: CGImage, turns: Int) -> CGImage? {
        let quarter = CropGeometry.normalisedTurns(turns)
        guard quarter != 0 else { return image }
        let size = CropGeometry.rotatedSize(CGSize(width: image.width, height: image.height), turns: quarter)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.interpolationQuality = .none
        // Core Graphics counts up from the bottom left: a clockwise turn on screen is a
        // negative angle here, about the canvas centre.
        c.translateBy(x: size.width / 2, y: size.height / 2)
        c.rotate(by: -CGFloat(quarter) * .pi / 2)
        c.draw(image, in: CGRect(x: -CGFloat(image.width) / 2, y: -CGFloat(image.height) / 2,
                                 width: CGFloat(image.width), height: CGFloat(image.height)))
        return c.makeImage()
    }

    /// The photo at `url` upright at full size (a RAW developed by ImageIO), turned and cropped.
    public static func renderPhoto(at url: URL, turns: Int, crop: CGRect, maxPixel: Int = 8192) -> CGImage? {
        guard let photo = MediaStill.photo(at: url, maxPixel: maxPixel) else { return nil }
        return apply(photo, turns: turns, crop: crop)
    }
}

extension ManifestFactory.DerivedMethod {
    /// A photo turned and/or cropped into new pixels.
    public static let rotateCrop = "picture turned and cropped into a new image; source metadata not carried over"
    /// One frame of a video, saved as a still.
    public static let frame = "one video frame saved as a new image; source metadata not carried over"
}
