import AVFoundation
import CoreGraphics
import Foundation
import ImageIO

/// A still picture from a capture, decoded in memory and never written anywhere: a photo
/// scaled down, or one frame of a video.
public enum MediaStill {
    /// A photo upright, its longest side at most `maxPixel`. A RAW photo is developed by
    /// ImageIO; nothing is cached.
    public static func photo(at url: URL, maxPixel: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: false,
        ] as CFDictionary)
    }

    /// The video frame at `seconds` exactly (no nearby keyframe stands in for it), upright.
    public static func videoFrame(at url: URL, seconds: Double, maxPixel: Int) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        return try? await generator.image(at: CMTime(seconds: max(0, seconds), preferredTimescale: 600)).image
    }

    /// A still for `item`: the photo, or a video's frame at `seconds`; nil for audio and noise logs.
    public static func of(_ item: EvidenceItem, at url: URL, seconds: Double = 0, maxPixel: Int) async -> CGImage? {
        switch item.kind {
        case .photo: photo(at: url, maxPixel: maxPixel)
        case .video: await videoFrame(at: url, seconds: seconds, maxPixel: maxPixel)
        case .audio, .log: nil
        }
    }
}
