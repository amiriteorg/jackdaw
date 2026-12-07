#if DEBUG
import AVFoundation
import JackdawKit
import UIKit

/// `-JackdawSeed`: fills an empty library with generated, signed samples (photos with a plate
/// to cover, a recording) so the library, gallery and cover tools can be exercised in the
/// Simulator, which has no camera. Debug builds only.
enum DebugSeed {
    @MainActor
    static func runIfRequested(_ model: AppModel) async {
        guard ProcessInfo.processInfo.arguments.contains("-JackdawSeed"), model.items.isEmpty else { return }
        let base = Date().addingTimeInterval(-3 * 3600)
        let scenes: [(String, UIColor, UIColor)] = [
            ("KX 4471 B", UIColor(red: 0.16, green: 0.20, blue: 0.27, alpha: 1), UIColor(red: 0.85, green: 0.55, blue: 0.35, alpha: 1)),
            ("GATE 7", UIColor(red: 0.10, green: 0.12, blue: 0.14, alpha: 1), UIColor(red: 0.35, green: 0.45, blue: 0.55, alpha: 1)),
            ("NO ENTRY", UIColor(red: 0.20, green: 0.18, blue: 0.16, alpha: 1), UIColor(red: 0.70, green: 0.66, blue: 0.58, alpha: 1))
        ]
        for (i, scene) in scenes.enumerated() {
            let url = model.newScratchURL(extension: "jpg")
            guard let data = image(text: scene.0, top: scene.1, bottom: scene.2).jpegData(compressionQuality: 0.9) else { continue }
            try? data.write(to: url)
            let when = base.addingTimeInterval(Double(i) * 1700)
            // The first sample carries a location (a public square), for the location tools.
            let place = i == 0 ? CaptureLocation(latitude: 52.516275, longitude: 13.377704, horizontalAccuracy: 8, altitude: nil, timestamp: when) : nil
            let context = model.captureContext(at: when, location: place, settings: ["camera": "Back Wide", "pipeline": "Generated sample (debug)"])
            model.submit(file: url, kind: .photo, format: .jpeg, context: context)
        }
        let wav = model.newScratchURL(extension: "wav")
        if (try? tone(at: wav, seconds: 14)) != nil {
            let context = model.captureContext(at: base.addingTimeInterval(6000), location: nil, duration: 14,
                                               settings: ["encoding": "Linear PCM", "sample_rate_hz": "48000", "bit_depth": "24"],
                                               markers: [3.2, 9.5])
            model.submit(file: wav, kind: .audio, format: .wav, context: context)
        }
        if ProcessInfo.processInfo.arguments.contains("-JackdawSeedMore") { await more(model) }
    }

    /// `-JackdawSeedMore` as well: a library like a working one, with portrait and landscape
    /// photos, short videos and recordings spread over several days.
    @MainActor
    private static func more(_ model: AppModel) async {
        let now = Date()
        for i in 0..<36 {
            let when = now.addingTimeInterval(-Double(i) * 5 * 3600 - 9 * 3600)
            let hue = CGFloat(i % 12) / 12
            let top = UIColor(hue: hue, saturation: 0.35, brightness: 0.25, alpha: 1)
            let bottom = UIColor(hue: hue, saturation: 0.45, brightness: 0.75, alpha: 1)
            switch i % 6 {
            case 4:
                let url = model.newScratchURL(extension: "mov")
                guard (try? await movie(at: url, seconds: 4, portrait: i % 12 == 4, hue: hue)) != nil else { continue }
                let context = model.captureContext(at: when, location: nil, duration: 4,
                                                   settings: ["camera": "Back Wide", "pipeline": "Generated sample (debug)", "codec": "H.264"])
                model.submit(file: url, kind: .video, format: .quickTime, context: context)
            case 5:
                let url = model.newScratchURL(extension: "wav")
                guard (try? tone(at: url, seconds: Double(8 + i))) != nil else { continue }
                let context = model.captureContext(at: when, location: nil, duration: Double(8 + i),
                                                   settings: ["encoding": "Linear PCM", "sample_rate_hz": "48000", "bit_depth": "24"])
                model.submit(file: url, kind: .audio, format: .wav, context: context)
            default:
                let url = model.newScratchURL(extension: "jpg")
                let portrait = i % 3 == 1
                guard let data = image(text: String(format: "%03d", i), top: top, bottom: bottom, portrait: portrait)
                    .jpegData(compressionQuality: 0.85) else { continue }
                try? data.write(to: url)
                let context = model.captureContext(at: when, location: nil, settings: ["camera": "Back Wide", "pipeline": "Generated sample (debug)"])
                model.submit(file: url, kind: .photo, format: .jpeg, context: context)
            }
        }
    }

    /// A short H.264 movie: a coloured field with a moving bar, so playback and frame steps show.
    private static func movie(at url: URL, seconds: Int, portrait: Bool, hue: CGFloat) async throws {
        let size = portrait ? CGSize(width: 720, height: 1280) : CGSize(width: 1280, height: 720)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: size.width, kCVPixelBufferHeightKey as String: size.height
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        let fps = 30
        for frame in 0..<(seconds * fps) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            guard let pool = adaptor.pixelBufferPool else { break }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { break }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: Int(size.width), height: Int(size.height),
                                   bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                   space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                ctx.setFillColor(UIColor(hue: hue, saturation: 0.4, brightness: 0.35, alpha: 1).cgColor)
                ctx.fill(CGRect(origin: .zero, size: size))
                ctx.setFillColor(UIColor.white.cgColor)
                let x = CGFloat(frame % fps) / CGFloat(fps) * (size.width - 80)
                ctx.fill(CGRect(x: x, y: size.height / 2 - 40, width: 80, height: 80))
                ctx.fill(CGRect(x: 20, y: 20, width: CGFloat(frame / fps + 1) * 40, height: 16))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    private static func image(text: String, top: UIColor, bottom: UIColor, portrait: Bool = false) -> UIImage {
        let size = portrait ? CGSize(width: 1800, height: 2400) : CGSize(width: 2400, height: 1800)
        return UIGraphicsImageRenderer(size: size, format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }()).image { ctx in
            let cg = ctx.cgContext
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [top.cgColor, bottom.cgColor] as CFArray, locations: [0, 1])!
            cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
            UIColor(white: 0.05, alpha: 1).setFill()
            for (x, w, h) in [(0, 520, 900), (560, 380, 1150), (980, 640, 760), (1660, 300, 1300), (2000, 400, 980)] as [(CGFloat, CGFloat, CGFloat)] {
                cg.fill(CGRect(x: x, y: size.height - h, width: w, height: h))
                UIColor(red: 1, green: 0.85, blue: 0.55, alpha: 0.55).setFill()
                var y = size.height - h + 60
                while y < size.height - 120 {
                    var wx = x + 40
                    while wx < x + w - 60 { if Int(wx + y) % 3 != 0 { cg.fill(CGRect(x: wx, y: y, width: 34, height: 48)) }; wx += 78 }
                    y += 110
                }
                UIColor(white: 0.05, alpha: 1).setFill()
            }
            let plate = CGRect(x: 860, y: 1180, width: 680, height: 190)
            UIColor(white: 0.94, alpha: 1).setFill()
            cg.fill(plate)
            let style = NSMutableParagraphStyle(); style.alignment = .center
            (text as NSString).draw(in: plate.insetBy(dx: 10, dy: 30), withAttributes: [
                .font: UIFont.monospacedSystemFont(ofSize: 110, weight: .bold), .foregroundColor: UIColor.black, .paragraphStyle: style
            ])
        }
    }

    private static func tone(at url: URL, seconds: Double) throws {
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
        ])
        let format = file.processingFormat
        let frames = AVAudioFrameCount(format.sampleRate * seconds)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        let samples = buffer.floatChannelData![0]
        for i in 0..<Int(frames) {
            let t = Double(i) / format.sampleRate
            // Speech-like bursts: a carrier shaped by a slow, uneven envelope.
            let envelope = max(0, sin(t * 2.1) * sin(t * 0.7 + 1)) * (0.5 + 0.5 * sin(t * 13))
            samples[i] = Float(sin(2 * .pi * 180 * t) * envelope * 0.6)
        }
        try file.write(from: buffer)
    }
}
#endif
