import Foundation
import ImageIO
import Vision

/// Reads printed and handwritten text in a photo with Apple's Vision framework, on the device.
public enum TextRecognizer {
    public enum Failure: Error, LocalizedError {
        case unreadableImage
        public var errorDescription: String? { "The photo couldn't be read." }
    }

    /// The lines of text in the image at `url`, top to bottom. Large images (RAW included) are
    /// decoded at a reduced size, which is plenty for reading text and keeps memory down.
    public static func recognize(imageAt url: URL, maxPixelSize: Int = 4096) throws -> String {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
              ] as CFDictionary)
        else { throw Failure.unreadableImage }
        return try recognize(image)
    }

    public static func recognize(_ image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])
        let observations = request.results ?? []
        return observations
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n")
    }
}
