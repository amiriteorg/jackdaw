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
            let context = model.captureContext(at: when, location: nil, settings: ["camera": "Back Wide", "pipeline": "Generated sample (debug)"])
            model.submit(file: url, kind: .photo, format: .jpeg, context: context)
        }
        let wav = model.newScratchURL(extension: "wav")
        if (try? tone(at: wav, seconds: 14)) != nil {
            let context = model.captureContext(at: base.addingTimeInterval(6000), location: nil, duration: 14,
                                               settings: ["encoding": "Linear PCM", "sample_rate_hz": "48000", "bit_depth": "24"],
                                               markers: [3.2, 9.5])
            model.submit(file: wav, kind: .audio, format: .wav, context: context)
        }
    }

    private static func image(text: String, top: UIColor, bottom: UIColor) -> UIImage {
        let size = CGSize(width: 2400, height: 1800)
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
