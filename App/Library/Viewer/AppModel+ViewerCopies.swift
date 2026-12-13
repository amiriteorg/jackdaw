import CoreGraphics
import Foundation
import ImageIO
import JackdawKit

/// A copy whose pixels couldn't be drawn from the original.
struct CopyNotDrawn: LocalizedError {
    var errorDescription: String? { "The copy couldn't be drawn from the original." }
}

extension AppModel {
    /// A photo turned and/or cropped, signed as a copy of it. The original file is only read.
    func makeRotateCropCopy(of item: EvidenceItem, turns: Int, crop: CGRect) async throws -> EvidenceItem {
        let source = mediaURL(for: item)
        let rendered = Self.copyURL(extension: "jpg")
        let quarter = CropGeometry.normalisedTurns(turns)
        // The description names the crop in pixels of the photo's upright size, read from its
        // header (no decode).
        let upright = await Task.detached(priority: .userInitiated) { () -> CGSize? in
            guard let image = CGImageSourceCreateWithURL(source as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
            else { return nil }
            let size = ScreenImage.pixelSize(image)
            return size == .zero ? nil : size
        }.value
        let cropSize = upright.map { size -> CGSize? in
            let turned = CropGeometry.rotatedSize(size, turns: quarter)
            let rect = CropGeometry.pixelRect(normalised: crop, in: turned)
            return rect.size == turned ? nil : rect.size
        } ?? nil
        let edit = CropGeometry.describe(turns: quarter, cropPixels: cropSize)
        var details = ["quarter_turns_clockwise": "\(quarter)"]
        details["crop_normalised"] = String(format: "%.4f,%.4f,%.4f,%.4f", crop.minX, crop.minY, crop.width, crop.height)
        return try await signCopy(of: item, at: rendered, format: .jpeg, kind: "Rotated or cropped", edit: edit,
                                  method: ManifestFactory.DerivedMethod.rotateCrop, details: details, copyKind: .photo) {
            guard let picture = ImageEditRenderer.renderPhoto(at: source, turns: quarter, crop: crop) else {
                throw CopyNotDrawn()
            }
            try ComparisonRenderer.writeJPEG(picture, to: rendered)
            return nil
        }
    }

    /// The video frame at `seconds` (exactly that frame, upright), signed as a photo copy of
    /// the video.
    func makeFrameCopy(of item: EvidenceItem, at seconds: Double, fps: Double) async throws -> EvidenceItem {
        let source = mediaURL(for: item)
        let rendered = Self.copyURL(extension: "jpg")
        let frame = VideoScrub.frameIndex(at: seconds, fps: fps)
        let edit = "Frame \(frame + 1) at \(VideoScrub.timecode(seconds, fps: fps))"
        let details = ["frame_index": "\(frame)", "frame_time_s": String(format: "%.4f", seconds)]
        return try await signCopy(of: item, at: rendered, format: .jpeg, kind: "Frame", edit: edit,
                                  method: ManifestFactory.DerivedMethod.frame, details: details, copyKind: .photo) {
            guard let picture = await MediaStill.videoFrame(at: source, seconds: seconds, maxPixel: 8192) else {
                throw CopyNotDrawn()
            }
            try ComparisonRenderer.writeJPEG(picture, to: rendered)
            return nil
        }
    }
}
