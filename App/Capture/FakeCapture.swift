#if DEBUG
@preconcurrency import AVFoundation
import JackdawCore
import UIKit

/// Files for the stand-in camera (`-JackdawFakeCamera`, debug builds only), so a series of
/// photos or a recording made in the Simulator, which has no camera, goes through signing,
/// the library and the inspector like a real one. The pictures are generated, not captured.
enum FakeCapture {
    /// The settings signed with a stand-in capture: it says plainly what it is.
    static let settings = ["camera": "stand-in (debug build, no camera)"]

    /// A small generated JPEG.
    static func photo(to url: URL) throws -> URL {
        let size = CGSize(width: 300, height: 400)
        let image = UIGraphicsImageRenderer(size: size).image { context in
            let colors = [UIColor(red: 0.16, green: 0.2, blue: 0.3, alpha: 1).cgColor, UIColor(red: 0.86, green: 0.55, blue: 0.36, alpha: 1).cgColor]
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1])!
            context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
            // A moving mark, so each photo of a series differs.
            let x = CGFloat(Int(Date().timeIntervalSince1970 * 10) % 280)
            UIColor(white: 0.06, alpha: 1).setFill()
            context.fill(CGRect(x: x, y: 220, width: 20, height: 180))
        }
        guard let data = image.jpegData(compressionQuality: 0.85) else { throw CocoaError(.fileWriteUnknown) }
        let file = url.deletingPathExtension().appendingPathExtension("jpg")
        try data.write(to: file, options: .atomic)
        return file
    }

    /// A short generated H.264 movie, written in 2-second fragments as the movie output writes.
    static func movie(to url: URL, seconds: Double) async throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = CMTime(seconds: MovieSegments.defaultSegmentSeconds, preferredTimescale: 600)
        let width = 180, height = 320
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        let frames = max(1, Int(seconds * 30))
        for frame in 0..<frames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            guard let pool = adaptor.pixelBufferPool else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { throw CocoaError(.fileWriteUnknown) }
            CVPixelBufferLockBaseAddress(buffer, [])
            // Row by row (a byte loop is slow in a debug build): bands that move each frame.
            let base = CVPixelBufferGetBaseAddress(buffer)!
            let row = CVPixelBufferGetBytesPerRow(buffer)
            for y in 0..<height { memset(base + y * row, Int32((y &+ frame &* 5) & 0xff), row) }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
        }
        input.markAsFinished()
        await writer.finishWriting()
        if let error = writer.error { throw error }
    }
}
#endif
