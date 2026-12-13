import AVFoundation
import JackdawKit
import SwiftUI

/// A video's controls in the viewer: a filmstrip of its frames to scrub, frame by frame
/// stepping, speed from 0.25× to 2×, mute, the markers to jump to, and saving the frame
/// showing as a signed copy. Nothing here writes to the video.
struct ViewerVideoControls: View {
    let model: PlayerModel
    let url: URL
    var markers: [TimeInterval] = []
    /// Saves the frame showing as a signed copy; nil where there is no library item (Verify).
    var saveFrame: ((_ seconds: Double, _ fps: Double) async -> Void)?
    @State private var saving = false

    var body: some View {
        VStack(spacing: Theme.Space.s) {
            if !markers.isEmpty {
                MarkerChips(markers: markers) { model.seek(to: $0) }
            }
            VideoScrubber(model: model, url: url, markers: markers)
                .padding(.horizontal, Theme.Space.l)
            times.padding(.horizontal, Theme.Space.l)
            transport
        }
    }

    private var times: some View {
        HStack {
            Text(VideoScrub.timecode(model.time, fps: model.frameRate))
                .font(Theme.TypeScale.body.monospacedDigit())
                .foregroundStyle(Theme.primary)
                .accessibilityIdentifier("video.time")
            Text("Frame \(VideoScrub.frameIndex(at: model.time, fps: model.frameRate) + 1)")
                .font(Theme.TypeScale.support.monospacedDigit())
                .foregroundStyle(Theme.secondary)
                .accessibilityIdentifier("video.frame")
            Spacer()
            Text(VideoScrub.timecode(model.duration, fps: model.frameRate))
                .font(Theme.TypeScale.body.monospacedDigit())
                .foregroundStyle(Theme.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var transport: some View {
        HStack(spacing: 0) {
            Menu {
                ForEach(VideoScrub.speeds, id: \.self) { rate in
                    Button { model.rate = rate } label: {
                        if model.rate == rate { Label(VideoScrub.speedLabel(rate), systemImage: "checkmark") } else { Text(VideoScrub.speedLabel(rate)) }
                    }
                }
            } label: {
                Text(VideoScrub.speedLabel(model.rate))
                    .font(Theme.TypeScale.body.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Theme.primary)
                    .frame(width: 52, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Playback speed")
            .accessibilityValue(VideoScrub.speedLabel(model.rate))
            .accessibilityIdentifier("video.speed")
            Spacer(minLength: 0)
            icon("backward.frame.fill", "Previous frame", id: "video.frameBack") { model.step(-1) }
            Spacer(minLength: 0)
            Button { model.toggle() } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Theme.onPale)
                    .frame(width: 56, height: 56)
                    .background(Theme.palePill, in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.5), lineWidth: 1))
            }
            .accessibilityLabel(model.isPlaying ? "Pause" : "Play")
            .accessibilityIdentifier("video.play")
            Spacer(minLength: 0)
            icon("forward.frame.fill", "Next frame", id: "video.frameForward") { model.step(1) }
            Spacer(minLength: 0)
            icon(model.muted ? "speaker.slash.fill" : "speaker.wave.2.fill", model.muted ? "Unmute" : "Mute", id: "video.mute") {
                model.muted.toggle()
            }
            if let saveFrame {
                Spacer(minLength: 0)
                Button {
                    model.player.pause()
                    let time = model.time, fps = model.frameRate
                    saving = true
                    Task {
                        await saveFrame(time, fps)
                        saving = false
                    }
                } label: {
                    Group {
                        if saving { ProgressView() } else { Image(systemName: "photo.badge.plus").font(.system(size: 19, weight: .medium)) }
                    }
                    .foregroundStyle(Theme.primary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                }
                .disabled(saving)
                .accessibilityLabel("Save frame")
                .accessibilityHint("Saves the frame showing as a signed copy. The video is unchanged.")
                .accessibilityIdentifier("video.saveFrame")
            }
        }
        .padding(.horizontal, Theme.Space.l)
    }

    private func icon(_ symbol: String, _ label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 19, weight: .medium)).foregroundStyle(Theme.primary)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }
}

/// The video's frames in a strip: drag along it to scrub (exact frames), the playhead in Eye
/// Pale, markers in amber.
struct VideoScrubber: View {
    let model: PlayerModel
    let url: URL
    var markers: [TimeInterval] = []
    @State private var frames: VideoFilmstrip.Strip?
    @Environment(\.displayScale) private var displayScale

    static let height: CGFloat = 44

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .leading) {
                strip(width: width)
                ForEach(Array(markers.enumerated()), id: \.offset) { _, marker in
                    Rectangle().fill(Theme.attention).frame(width: 2, height: Self.height)
                        .offset(x: VideoScrub.x(at: marker, width: width, duration: model.duration) - 1)
                        .allowsHitTesting(false)
                }
                // The playhead: a pale bar with a dark rim, readable over any frame.
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Theme.eye)
                    .frame(width: 4, height: Self.height + 8)
                    .overlay(RoundedRectangle(cornerRadius: 2, style: .continuous).strokeBorder(.black.opacity(0.5), lineWidth: 1))
                    .offset(x: VideoScrub.x(at: model.time, width: width, duration: model.duration) - 2)
                    .allowsHitTesting(false)
            }
            .frame(height: Self.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                guard model.duration > 0 else { return }
                model.scrub(to: VideoScrub.time(atX: value.location.x, width: width, duration: model.duration))
            })
            .task(id: "\(url.path)|\(Int(width))") {
                guard width > 0 else { return }
                frames = await VideoFilmstrip.shared.strip(url: url, width: width, height: Self.height, scale: displayScale)
            }
        }
        .frame(height: Self.height + 8)
        .accessibilityElement()
        .accessibilityLabel("Video position")
        .accessibilityValue(VideoScrub.timecode(model.time, fps: model.frameRate))
        .accessibilityAdjustableAction { direction in model.skip(direction == .increment ? 1 : -1) }
        .accessibilityIdentifier("video.scrubber")
    }

    @ViewBuilder private func strip(width: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.thumb, style: .continuous)
        HStack(spacing: 0) {
            if let frames, !frames.images.isEmpty {
                ForEach(Array(frames.images.enumerated()), id: \.offset) { _, image in
                    Group {
                        if let image { Image(uiImage: image).resizable().scaledToFill() } else { Theme.raised }
                    }
                    .frame(width: width / CGFloat(frames.images.count), height: Self.height)
                    .clipped()
                }
            } else {
                Theme.raised.frame(width: width, height: Self.height)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.rim, lineWidth: 1))
        .accessibilityHidden(true)
    }
}

/// Thumbnails along a video, made off the main thread with AVFoundation and kept for the
/// last few videos only.
@MainActor
final class VideoFilmstrip {
    static let shared = VideoFilmstrip()

    struct Strip: Sendable {
        var images: [UIImage?]
    }

    private var cache = BoundedCache<String, Strip>(countLimit: 6, costLimit: 48 << 20)

    func strip(url: URL, width: CGFloat, height: CGFloat, scale: CGFloat) async -> Strip? {
        let key = "\(url.path)|\(Int(width))"
        if let cached = cache.value(for: key) { return cached }
        let made = await MediaWorkGate.thumbnails.run { await Self.make(url: url, width: width, height: height, scale: scale) }
        guard let made else { return nil }
        let cost = made.images.compactMap { $0?.cgImage.map { $0.bytesPerRow * $0.height } }.reduce(0, +)
        cache.insert(made, for: key, cost: cost)
        return made
    }

    nonisolated private static func make(url: URL, width: CGFloat, height: CGFloat, scale: CGFloat) async -> Strip? {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration).seconds, duration > 0,
              let track = try? await asset.loadTracks(withMediaType: .video).first,
              let natural = try? await track.load(.naturalSize),
              let transform = try? await track.load(.preferredTransform) else { return nil }
        let upright = natural.applying(transform)
        let aspect = abs(upright.width) / max(abs(upright.height), 1)
        let count = VideoScrub.thumbnailCount(width: width, height: height, aspect: aspect)
        let times = VideoScrub.thumbnailTimes(duration: duration, count: count)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let side = height * scale * max(aspect, 1)
        generator.maximumSize = CGSize(width: side, height: side)
        // Close enough for a thumbnail; decoding exact frames would cost far more.
        let tolerance = CMTime(seconds: duration / Double(count) / 2, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        var images = [UIImage?](repeating: nil, count: count)
        let cmTimes = times.map { CMTime(seconds: $0, preferredTimescale: 600) }
        for await result in generator.images(for: cmTimes) {
            guard let index = cmTimes.firstIndex(of: result.requestedTime), let image = try? result.image else { continue }
            images[index] = UIImage(cgImage: image)
        }
        return Strip(images: images)
    }
}
