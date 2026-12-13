#if DEBUG
import AVFoundation
import CoreImage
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
            // The first sample carries a location (a public square) and environmental telemetry.
            let place = i == 0 ? CaptureLocation(latitude: 52.516275, longitude: 13.377704, horizontalAccuracy: 8, altitude: 34.0, timestamp: when) : nil
            let env: EnvironmentalContext? = place.map { loc in
                let sun = SunCalc.position(at: when, latitude: loc.latitude, longitude: loc.longitude)
                return EnvironmentalContext(
                    barometricPressureHPa: 1013.25,
                    headingTrueDegrees: 142.0,
                    pitchDegrees: 86.5,
                    rollDegrees: 0.4,
                    yawDegrees: -52.0,
                    attitudeQuaternion: [0.70, 0.71, 0.02, -0.03],
                    attitudeReferenceFrame: "xTrueNorthZVertical",
                    solarAltitudeDegrees: sun.altitudeDegrees,
                    solarAzimuthDegrees: sun.azimuthDegrees
                )
            }
            let context = model.captureContext(at: when, location: place, settings: ["camera": "Back Wide", "pipeline": "Generated sample (debug)"], environment: env)
            model.submit(file: url, kind: .photo, format: .jpeg, context: context)
        }
        let wav = model.newScratchURL(extension: "wav")
        if (try? tone(at: wav, seconds: 14)) != nil {
            let context = model.captureContext(at: base.addingTimeInterval(6000), location: nil, duration: 14,
                                               settings: ["encoding": "Linear PCM", "sample_rate_hz": "48000", "bit_depth": "24"],
                                               markers: [3.2, 9.5])
            model.submit(file: wav, kind: .audio, format: .wav, context: context)
        }
        if ProcessInfo.processInfo.arguments.contains("-JackdawSeedNotes") { await notes(model) }
        if ProcessInfo.processInfo.arguments.contains("-JackdawSeedTranscript") { await DictaphoneSeed.transcript(model) }
        if ProcessInfo.processInfo.arguments.contains("-JackdawSeedMore") { await more(model) }
        if ProcessInfo.processInfo.arguments.contains("-JackdawSeedRaw") { raw(model) }
        if ProcessInfo.processInfo.arguments.contains("-JackdawSeedBig") { big(model) }
        if ProcessInfo.processInfo.arguments.contains("-JackdawSeedVideo") { await video(model) }
        if ProcessInfo.processInfo.arguments.contains("-JackdawSeedLog") { noiseLog(model) }
    }

    /// `-JackdawSeedVideo` as well: a 6 s video with markers at 1.5 s and 4 s, for the
    /// viewer's player (filmstrip, frame steps, markers, saving a frame).
    @MainActor
    private static func video(_ model: AppModel) async {
        let url = model.newScratchURL(extension: "mov")
        guard (try? await movie(at: url, seconds: 6, portrait: false, hue: 0.58)) != nil else { return }
        let context = model.captureContext(at: Date().addingTimeInterval(-600), location: nil, duration: 6,
                                           settings: ["camera": "Back Wide", "pipeline": "Generated sample (debug)", "codec": "H.264",
                                                      "resolution": "1280 × 720", "frame_rate": "30 fps"],
                                           markers: [1.5, 4.0])
        model.submit(file: url, kind: .video, format: .quickTime, context: context)
    }

    /// `-JackdawSeedLog` as well: a two-minute noise log with a clip and a mark, signed like
    /// the sound level meter's.
    @MainActor
    private static func noiseLog(_ model: AppModel) {
        let start = Date().addingTimeInterval(-1200)
        let readings = (0..<120).map { (second: Int) -> NoiseReading in
            let t = Double(second)
            let loud: Double = second >= 60 && second < 72 ? 1 : 0
            let leq: Double = 48 + 6 * sin(t / 9) + 14 * loud
            let lmax: Double = 56 + 7 * sin(t / 7) + 16 * loud
            return NoiseLog.rounded(NoiseReading(second: second, leq: leq, lmax: lmax))
        }
        let log = NoiseLog(startedAt: start, endedAt: start.addingTimeInterval(120), calibrationOffset: 0, sampleRate: 48_000,
                           deviceModel: DeviceInfo.modelIdentifier, systemVersion: UIDevice.current.systemVersion,
                           appVersion: "debug", input: "Generated sample (debug)", threshold: 65, holdSeconds: 5,
                           readings: readings, markers: [30], clips: [.init(start: 60, seconds: 12)])
        let file = model.newScratchURL(extension: MediaFormat.svg.fileExtension)
        guard (try? Data(log.svg().utf8).write(to: file, options: .atomic)) != nil else { return }
        var context = model.captureContext(at: start, location: nil, duration: 120,
                                           settings: ["readings": "120, one per second (LAeq 1 s, LAFmax)", "input": "Generated sample (debug)"],
                                           markers: [30])
        context.libraryTitle = "Noise log"
        model.submit(file: file, kind: .log, format: .svg, context: context)
    }

    /// `-JackdawSeedBig` as well: four 48 MP JPEGs with sensor-like grain (about 15 MB each),
    /// like the main camera at full resolution, for timing the viewer and the grid.
    @MainActor
    private static func big(_ model: AppModel) {
        let now = Date()
        for i in 0..<4 {
            let url = model.newScratchURL(extension: "jpg")
            let hue = CGFloat(i) / 4
            let small = image(text: "48MP \(i + 1)", top: UIColor(hue: hue, saturation: 0.4, brightness: 0.3, alpha: 1),
                              bottom: UIColor(hue: hue, saturation: 0.5, brightness: 0.8, alpha: 1), portrait: i % 2 == 1)
            let size = i % 2 == 1 ? CGSize(width: 6048, height: 8064) : CGSize(width: 8064, height: 6048)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let grain = CIFilter(name: "CIRandomGenerator")?.outputImage?.cropped(to: CGRect(origin: .zero, size: size))
            let grainImage = grain.flatMap { CIContext().createCGImage($0, from: $0.extent) }
            let full = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
                small.draw(in: CGRect(origin: .zero, size: size))
                if let grainImage {
                    ctx.cgContext.setAlpha(0.12)
                    ctx.cgContext.draw(grainImage, in: CGRect(origin: .zero, size: size))
                }
            }
            guard let data = full.jpegData(compressionQuality: 0.9), (try? data.write(to: url)) != nil else { continue }
            let context = model.captureContext(at: now.addingTimeInterval(-Double(i) * 300 - 30), location: nil,
                                               settings: ["camera": "Back Wide", "pipeline": "Generated 48 MP sample (debug)"])
            model.submit(file: url, kind: .photo, format: .jpeg, context: context)
        }
    }

    /// `-JackdawSeedNotes` as well: notes on two photos and the recording that name the same
    /// phone number in different forms, so the connections between captures can be checked.
    @MainActor
    private static func notes(_ model: AppModel) async {
        for _ in 0..<240 where model.items.count < 4 { try? await Task.sleep(for: .milliseconds(250)) }
        let ordered = model.items.sorted { $0.createdAt < $1.createdAt }
        let texts = [
            "Caller gave +44 20 7946 0958 and tips@example.org near the gate.",
            "Same caller again, 0044 20 7946 0958.",
            "",
            "Read out https://example.net/leak?id=7&utm_source=chat on the call.",
        ]
        for (item, text) in zip(ordered, texts) where !text.isEmpty {
            try? await model.update(item.id) { $0.notes = text }
        }
    }

    /// `-JackdawSeedRaw` as well: eight 12 MP Bayer DNGs (24 MB each), like the camera's RAW
    /// captures, for checking how the library copes with decoding them.
    @MainActor
    private static func raw(_ model: AppModel) {
        let now = Date()
        for i in 0..<8 {
            let url = model.newScratchURL(extension: "dng")
            guard (try? dng(at: url, width: 4032, height: 3024, seed: i)) != nil else { continue }
            let context = model.captureContext(at: now.addingTimeInterval(-Double(i) * 600 - 60), location: nil,
                                               settings: ["camera": "Back Wide", "pipeline": "Generated Bayer RAW (debug)"])
            model.submit(file: url, kind: .photo, format: .dng, context: context)
        }
    }

    /// A minimal uncompressed RGGB DNG: gradients, so a decode shows something.
    private static func dng(at url: URL, width w: Int, height h: Int, seed: Int) throws {
        var pixels = [UInt16](repeating: 0, count: w * h)
        for y in 0..<h {
            let g = UInt16(y * 4000 / h + 800)
            for x in 0..<w {
                let r = UInt16((x * 3000 / w + seed * 300) % 4000 + 400)
                let b = UInt16(((x + y + seed * 97) % 512) * 6 + 300)
                switch (y & 1, x & 1) {
                case (0, 0): pixels[y * w + x] = r
                case (1, 1): pixels[y * w + x] = b
                default: pixels[y * w + x] = g
                }
            }
        }
        // (tag, type, count, value bytes) — types: 1 BYTE, 2 ASCII, 3 SHORT, 4 LONG, 5 RATIONAL, 10 SRATIONAL
        func le<T: FixedWidthInteger>(_ v: T) -> [UInt8] { withUnsafeBytes(of: v.littleEndian, Array.init) }
        func short(_ v: Int) -> [UInt8] { le(UInt16(v)) }
        func long(_ v: Int) -> [UInt8] { le(UInt32(v)) }
        func ascii(_ s: String) -> [UInt8] { Array(s.utf8) + [0] }
        let dataLength = w * h * 2
        var tags: [(UInt16, UInt16, Int, [UInt8])] = [
            (254, 4, 1, long(0)), (256, 4, 1, long(w)), (257, 4, 1, long(h)), (258, 3, 1, short(16)),
            (259, 3, 1, short(1)), (262, 3, 1, short(32803)), (271, 2, 5, ascii("Test")), (272, 2, 10, ascii("Synthetic")),
            (273, 4, 1, long(0)), (274, 3, 1, short(1)), (277, 3, 1, short(1)), (278, 4, 1, long(h)),
            (279, 4, 1, long(dataLength)), (284, 3, 1, short(1)), (33421, 3, 2, short(2) + short(2)),
            (33422, 1, 4, [0, 1, 1, 2]), (50706, 1, 4, [1, 4, 0, 0]), (50708, 2, 10, ascii("Synthetic")),
            (50717, 4, 1, long(65520)),
            (50721, 10, 9, [1, 0, 0, 0, 1, 0, 0, 0, 1].flatMap { le(Int32($0)) + le(Int32(1)) }),
            (50728, 5, 3, [1, 1, 1].flatMap { le(UInt32($0)) + le(UInt32(1)) }), (50778, 3, 1, short(21))
        ]
        tags.sort { $0.0 < $1.0 }
        let ifdSize = 2 + tags.count * 12 + 4
        var extra: [UInt8] = []
        var entries: [(UInt16, UInt16, Int, [UInt8]?, Int?)] = []
        for (tag, type, count, bytes) in tags {
            if bytes.count <= 4 {
                entries.append((tag, type, count, bytes + [UInt8](repeating: 0, count: 4 - bytes.count), nil))
            } else {
                entries.append((tag, type, count, nil, 8 + ifdSize + extra.count))
                extra += bytes
                if extra.count % 2 == 1 { extra.append(0) }
            }
        }
        let stripOffset = 8 + ifdSize + extra.count
        var file: [UInt8] = Array("II*".utf8) + [0] + long(8) + short(tags.count)
        for (tag, type, count, inline, offset) in entries {
            file += le(tag) + le(type) + long(count)
            file += tag == 273 ? long(stripOffset) : (inline ?? long(offset ?? 0))
        }
        file += long(0) + extra
        var data = Data(file)
        pixels.withUnsafeBytes { data.append(contentsOf: $0) }
        try data.write(to: url)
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
