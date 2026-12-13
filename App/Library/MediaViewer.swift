import AVFoundation
import AVKit
import ImageIO
import JackdawKit
import Observation
import SwiftUI

// MARK: - Playback

/// One player for audio and video, with time, rate and seeking, observed by the views.
@MainActor @Observable
final class PlayerModel {
    let player: AVPlayer
    private(set) var time: Double = 0
    private(set) var duration: Double = 0
    private(set) var isPlaying = false
    private(set) var frameRate: Double = 30
    var rate: Float = 1 { didSet { if isPlaying { player.rate = rate } } }
    /// Silences playback only; the file's sound is untouched.
    var muted = false { didSet { player.isMuted = muted } }
    private var observer: Any?
    /// Scrubbing: the seek under way, and where the finger has moved since.
    private var seeking = false
    private var pendingScrub: Double?
    private var previousAudio: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?

    init(url: URL) {
        player = AVPlayer(url: url)
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.time = t.seconds
                self.isPlaying = self.player.rate != 0
            }
        }
        Task { await load(url) }
    }

    private func load(_ url: URL) async {
        let asset = AVURLAsset(url: url)
        if let d = try? await asset.load(.duration) { duration = d.seconds }
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let fps = try? await track.load(.nominalFrameRate), fps > 0 { frameRate = Double(fps) }
    }

    func toggle() {
        if player.rate != 0 { player.pause() } else {
            // The dictaphone leaves the audio session set to record only, where playback is
            // silent. Playing switches it; the camera and dictaphone set their own again.
            let session = AVAudioSession.sharedInstance()
            if session.category != .playback {
                if previousAudio == nil { previousAudio = (session.category, session.mode, session.categoryOptions) }
                try? session.setCategory(.playback, mode: .default)
                try? session.setActive(true)
            }
            if duration > 0, time >= duration - 0.05 { seek(to: 0) }
            player.playImmediately(atRate: rate)
        }
        isPlaying = player.rate != 0
    }

    func seek(to seconds: Double) {
        let clamped = max(0, min(seconds, duration > 0 ? duration : seconds))
        time = clamped
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func skip(_ seconds: Double) { seek(to: time + seconds) }

    /// Follows a finger along the filmstrip: exact frames, one seek at a time, always ending
    /// on where the finger is now (a seek asked for while one runs waits, replacing any other
    /// waiting).
    func scrub(to seconds: Double) {
        let clamped = max(0, min(seconds, duration > 0 ? duration : seconds))
        time = clamped
        if player.rate != 0 { player.pause(); isPlaying = false }
        guard !seeking else { pendingScrub = clamped; return }
        seeking = true
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.seeking = false
                if let next = self.pendingScrub {
                    self.pendingScrub = nil
                    self.scrub(to: next)
                }
            }
        }
    }

    /// Step frames (video): pauses and moves exactly that many frames, with the player
    /// item's own frame stepping where it can, else an exact seek to that frame.
    func step(_ frames: Int) {
        player.pause()
        isPlaying = false
        guard let item = player.currentItem else { return }
        let before = player.currentTime().seconds
        if frames > 0 ? item.canStepForward : item.canStepBackward {
            item.step(byCount: frames)
        } else {
            let target = VideoScrub.stepped(from: time, by: frames, fps: frameRate, duration: duration)
            seek(to: VideoScrub.time(ofFrame: target, fps: frameRate) + 0.25 / max(frameRate, 1))
            return
        }
        // Stepping reports no time jump: read the new position once it lands.
        Task { @MainActor [weak self] in
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(25))
                guard let self else { return }
                let now = self.player.currentTime().seconds
                if now.isFinite, abs(now - before) > 1e-4 { self.time = now; return }
            }
        }
    }

    /// Pauses, and hands back the audio session as it was before playing (the camera's
    /// running capture session relies on its own setting).
    func stop() {
        player.pause()
        if let previous = previousAudio {
            try? AVAudioSession.sharedInstance().setCategory(previous.0, mode: previous.1, options: previous.2)
            previousAudio = nil
        }
    }

    /// "HH:MM:SS.ff" with frames for video, tenths for audio.
    func timecode(_ seconds: Double, video: Bool) -> String {
        let s = max(0, seconds)
        let whole = Int(s)
        let base = String(format: "%02d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
        if video { return base + String(format: ":%02d", Int((s - Double(whole)) * frameRate)) }
        return base + String(format: ".%d", Int((s - Double(whole)) * 10))
    }
}

// MARK: - Waveform

/// Peak levels of an audio file, read once off the main thread.
enum Waveform {
    static func peaks(of url: URL, bins: Int = 600) async -> [Float] {
        await Task.detached {
            guard let file = try? AVAudioFile(forReading: url) else { return [] }
            let format = file.processingFormat
            let total = AVAudioFrameCount(file.length)
            guard total > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65_536) else { return [] }
            let perBin = max(1, Int(total) / bins)
            var peaks = [Float](repeating: 0, count: bins)
            var frameIndex = 0
            while file.framePosition < file.length {
                do { try file.read(into: buffer, frameCount: 65_536) } catch { break }
                guard let data = buffer.floatChannelData else { break }
                // Every channel: a stereo recording's voice may be on one side.
                for c in 0..<Int(format.channelCount) {
                    let channel = data[c]
                    for i in 0..<Int(buffer.frameLength) {
                        let bin = min(bins - 1, (frameIndex + i) / perBin)
                        peaks[bin] = max(peaks[bin], abs(channel[i]))
                    }
                }
                frameIndex += Int(buffer.frameLength)
            }
            let top = max(peaks.max() ?? 1, 0.0001)
            return peaks.map { $0 / top }
        }.value
    }
}

/// The scrubbing timeline: waveform (or a plain track), marker flags, playhead. Drag to seek.
struct Timeline: View {
    let model: PlayerModel
    let peaks: [Float]
    let markers: [TimeInterval]

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let progress = model.duration > 0 ? model.time / model.duration : 0
            ZStack(alignment: .leading) {
                Canvas { context, size in
                    if peaks.isEmpty {
                        context.fill(Path(CGRect(x: 0, y: size.height / 2 - 1, width: size.width, height: 2)), with: .color(Theme.tertiary))
                        return
                    }
                    let bar = size.width / CGFloat(peaks.count)
                    for (i, peak) in peaks.enumerated() {
                        let h = max(1.5, CGFloat(peak) * size.height)
                        let x = CGFloat(i) * bar
                        let played = x / size.width <= progress
                        context.fill(Path(CGRect(x: x, y: (size.height - h) / 2, width: max(1, bar * 0.7), height: h)),
                                     with: .color(played ? Theme.primary : Theme.tertiary))
                    }
                }
                ForEach(Array(markers.enumerated()), id: \.offset) { _, marker in
                    if model.duration > 0 {
                        Rectangle().fill(Theme.attention).frame(width: 2)
                            .overlay(alignment: .top) { Image(systemName: "flag.fill").font(.system(size: 9)).foregroundStyle(Theme.attention).offset(x: 4, y: -12) }
                            .offset(x: width * marker / model.duration)
                    }
                }
                // Eye Pale: red means live or recording.
                Rectangle().fill(Theme.eye).frame(width: 2).offset(x: width * progress - 1)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                guard model.duration > 0 else { return }
                model.seek(to: Double(max(0, min(1, value.location.x / width))) * model.duration)
            })
        }
        .frame(height: 64)
        .padding(.top, 12)
        .accessibilityElement()
        .accessibilityLabel("Timeline")
        .accessibilityValue(model.timecode(model.time, video: false))
        .accessibilityAdjustableAction { direction in
            model.skip(direction == .increment ? 5 : -5)
        }
    }
}

/// Transport: timecode, play/pause, jumps, frame steps (video) and speed.
struct Transport: View {
    let model: PlayerModel
    let video: Bool

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text(model.timecode(model.time, video: video)).font(Theme.mono(.subheadline))
                Spacer()
                Text(model.timecode(model.duration, video: video)).font(Theme.mono(.subheadline)).foregroundStyle(Theme.secondary)
            }
            HStack(spacing: 22) {
                if video {
                    button("backward.frame.fill", "Previous frame") { model.step(-1) }
                } else {
                    // Balances the speed menu on the right, so play sits in the middle.
                    Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
                }
                button("gobackward.15", "Back 15 seconds") { model.skip(-15) }
                Button { model.toggle() } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(Theme.onPale)
                        .frame(width: 56, height: 56)
                        .background(Theme.palePill, in: Circle())
                        .overlay(Circle().strokeBorder(.white.opacity(0.5), lineWidth: 1))
                }
                .accessibilityLabel(model.isPlaying ? "Pause" : "Play")
                button("goforward.15", "Forward 15 seconds") { model.skip(15) }
                if video {
                    button("forward.frame.fill", "Next frame") { model.step(1) }
                } else {
                    Menu {
                        ForEach([0.75, 1, 1.25, 1.5, 2] as [Float], id: \.self) { r in
                            Button(r == 1 ? "1×" : String(format: "%g×", r)) { model.rate = r }
                        }
                    } label: {
                        Text(model.rate == 1 ? "1×" : String(format: "%g×", model.rate))
                            .font(Theme.mono(.subheadline, weight: .semibold))
                            .foregroundStyle(Theme.primary)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Playback speed")
                }
            }
        }
    }

    private func button(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 20, weight: .medium)).foregroundStyle(Theme.primary).frame(width: 44, height: 44)
        }
        .accessibilityLabel(label)
    }
}

/// Video frame, sized to its aspect, without the system controls (the transport replaces them).
struct VideoSurface: UIViewRepresentable {
    let player: AVPlayer
    /// Clear in the viewer, where a poster frame sits behind until the video draws.
    var background: UIColor = .black

    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        view.backgroundColor = background
        return view
    }

    func updateUIView(_ view: PlayerView, context: Context) {}
}

// MARK: - Photo

/// Full-screen photo with pinch to zoom, double-tap to zoom, pan when zoomed.
struct ZoomablePhoto: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZoomableImage(url: url)
            .ignoresSafeArea()
            .overlay(alignment: .topTrailing) {
                IconButton(symbol: "xmark", label: "Close") { dismiss() }.padding(16)
            }
            .statusBarHidden()
            .preferredColorScheme(.dark)
    }
}

/// Luminance histogram of a photo, from a small rendering.
struct Histogram: View {
    let url: URL
    @State private var bins: [Float] = []

    var body: some View {
        Canvas { context, size in
            guard !bins.isEmpty else { return }
            let w = size.width / CGFloat(bins.count)
            var path = Path()
            path.move(to: CGPoint(x: 0, y: size.height))
            for (i, v) in bins.enumerated() {
                path.addLine(to: CGPoint(x: CGFloat(i) * w, y: size.height * (1 - CGFloat(v))))
            }
            path.addLine(to: CGPoint(x: size.width, y: size.height))
            path.closeSubpath()
            context.fill(path, with: .color(Theme.primary.opacity(0.75)))
            // Clipping warnings: anything piled in the outermost bins.
            if (bins.first ?? 0) > 0.6 { context.fill(Path(CGRect(x: 0, y: 0, width: 3, height: size.height)), with: .color(Theme.attention)) }
            if (bins.last ?? 0) > 0.6 { context.fill(Path(CGRect(x: size.width - 3, y: 0, width: 3, height: size.height)), with: .color(Theme.live)) }
        }
        .frame(height: 56)
        .accessibilityLabel("Histogram")
        .task(id: url) { bins = await Self.compute(url) }
    }

    static func compute(_ url: URL) async -> [Float] {
        await Task.detached {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 320
                  ] as CFDictionary) else { return [] }
            let width = cg.width, height = cg.height
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            guard let ctx = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            var counts = [Float](repeating: 0, count: 64)
            for i in stride(from: 0, to: pixels.count, by: 4) {
                let luma = 0.2126 * Float(pixels[i]) + 0.7152 * Float(pixels[i + 1]) + 0.0722 * Float(pixels[i + 2])
                counts[min(63, Int(luma / 4))] += 1
            }
            let top = max(counts.max() ?? 1, 1)
            return counts.map { $0 / top }
        }.value
    }
}

// MARK: - Technical facts from the file itself

enum MediaFacts {
    static func of(url: URL, kind: EvidenceItem.Kind) async -> [(String, String)] {
        switch kind {
        case .photo: return photo(url)
        case .video, .audio: return await av(url)
        case .log: return NoiseLogPreview.facts(url)
        }
    }

    static func photo(_ url: URL) -> [(String, String)] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return [] }
        var rows: [(String, String)] = []
        if let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int {
            rows.append(("Pixels", "\(w) × \(h) (\(String(format: "%.1f", Double(w * h) / 1_000_000)) MP)"))
        }
        if let depth = props[kCGImagePropertyDepth] as? Int { rows.append(("Bit depth", "\(depth)-bit")) }
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        if let f = exif[kCGImagePropertyExifFNumber] as? Double { rows.append(("Aperture", String(format: "ƒ/%.1f", f))) }
        if let focal = exif[kCGImagePropertyExifFocalLenIn35mmFilm] as? Int { rows.append(("Focal length", "\(focal) mm (35 mm equiv.)")) }
        if let lens = exif[kCGImagePropertyExifLensModel] as? String { rows.append(("Lens", lens)) }
        if props[kCGImagePropertyGPSDictionary] == nil { rows.append(("GPS in file", "none")) }
        return rows
    }

    static func av(_ url: URL) async -> [(String, String)] {
        let asset = AVURLAsset(url: url)
        var rows: [(String, String)] = []
        if let video = try? await asset.loadTracks(withMediaType: .video).first {
            if let size = try? await video.load(.naturalSize) { rows.append(("Frame", "\(Int(size.width)) × \(Int(size.height))")) }
            if let fps = try? await video.load(.nominalFrameRate) { rows.append(("Frame rate", String(format: "%.2f fps", fps))) }
            if let rate = try? await video.load(.estimatedDataRate), rate > 0 { rows.append(("Video bitrate", String(format: "%.0f Mb/s", rate / 1_000_000))) }
            if let descs = try? await video.load(.formatDescriptions), let desc = descs.first {
                rows.append(("Video codec", fourCC(CMFormatDescriptionGetMediaSubType(desc))))
                if let ext = CMFormatDescriptionGetExtensions(desc) as? [String: Any] {
                    if let transfer = ext[kCMFormatDescriptionExtension_TransferFunction as String] as? String { rows.append(("Transfer", transfer)) }
                    if let primaries = ext[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String { rows.append(("Primaries", primaries)) }
                }
            }
        }
        if let audio = try? await asset.loadTracks(withMediaType: .audio).first,
           let descs = try? await audio.load(.formatDescriptions), let desc = descs.first,
           let basic = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee {
            let codec = basic.mFormatID == kAudioFormatLinearPCM ? "PCM \(basic.mBitsPerChannel)-bit" : fourCC(basic.mFormatID)
            rows.append(("Audio", "\(codec), \(String(format: "%.1f", basic.mSampleRate / 1000)) kHz, \(basic.mChannelsPerFrame) ch"))
        }
        return rows
    }

    static func fourCC(_ code: UInt32) -> String {
        let s = String(bytes: [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }, encoding: .ascii) ?? "?"
        switch s {
        case "apch": return "ProRes 422 HQ"
        case "apcn": return "ProRes 422"
        case "aprh": return "ProRes RAW HQ"
        case "aprn": return "ProRes RAW"
        case "hvc1": return "HEVC"
        case "avc1": return "H.264"
        case "aac ": return "AAC"
        default: return s
        }
    }
}
