import AVFoundation
import ImageIO
import JackdawKit
import SwiftUI

/// A small preview of a capture, generated in this process from the signed original and
/// kept in memory only. (The system thumbnail service is not used: it may keep its own
/// cache of what it rendered, outside the app's control.)
struct Thumbnail: View {
    let item: EvidenceItem?
    @Environment(AppModel.self) private var model
    @State private var image: UIImage?

    var body: some View {
        // A cached thumbnail shows in the first frame, so cells scrolled back into view don't
        // flash empty while the task runs.
        let shown = image ?? item.flatMap { ThumbnailCache.shared.cached($0.id) }
        ZStack {
            Rectangle().fill(Theme.inset)
            if let image = shown {
                Image(uiImage: image).resizable().scaledToFill()
            } else if let item {
                Image(systemName: Self.symbol(item.kind)).font(.system(size: 18)).foregroundStyle(Theme.secondary)
            } else {
                Image(systemName: "tray").font(.system(size: 18)).foregroundStyle(Theme.secondary)
            }
        }
        .task(id: item?.id) {
            image = nil
            guard let item, item.kind != .audio, item.kind != .log, ThumbnailCache.shared.cached(item.id) == nil else { return }
            image = await ThumbnailCache.shared.image(for: item, url: model.mediaURL(for: item))
        }
    }

    static func symbol(_ kind: EvidenceItem.Kind) -> String {
        switch kind {
        case .photo: "photo"
        case .video: "video"
        case .audio: "waveform"
        case .log: "chart.xyaxis.line"
        }
    }
}

@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()
    /// Bounded so a long scroll through a big library doesn't keep every thumbnail (about
    /// 0.4 MB each); iOS also empties it under memory pressure.
    private let cache: NSCache<NSUUID, UIImage> = {
        let cache = NSCache<NSUUID, UIImage>()
        cache.countLimit = 500
        cache.totalCostLimit = 96 << 20
        return cache
    }()

    func image(for item: EvidenceItem, url: URL) async -> UIImage? {
        if let hit = cache.object(forKey: item.id as NSUUID) { return hit }
        let kind = item.kind
        let started = ContinuousClock.now
        defer { PerfLog.duration("thumbnail ready \(url.pathExtension)", .now - started) }
        // A few at a time: a screen of RAW thumbnails decoded at once is enough memory
        // pressure for iOS to interrupt the camera. A cell scrolled away before its turn is
        // skipped.
        // Decoded and converted for the screen here, off the main thread, so a cell scrolled
        // into view only has to draw it.
        let image: UIImage? = await MediaWorkGate.thumbnails.run {
            let decodeStart = ContinuousClock.now
            defer { PerfLog.duration("thumbnail decode \(url.pathExtension)", .now - decodeStart) }
            let cgImage: CGImage? = switch kind {
            case .photo: Self.photoThumbnail(url)
            case .video: await Self.videoThumbnail(url)
            case .audio, .log: nil
            }
            return cgImage.map(ScreenImage.prepared)
        }
        guard let image else { return nil }
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        cache.setObject(image, forKey: item.id as NSUUID, cost: cost)
        return image
    }

    func cached(_ id: UUID) -> UIImage? { cache.object(forKey: id as NSUUID) }

    func clear() { cache.removeAllObjects() }

    /// Uses the preview embedded in the file when it is big enough (a DNG's usually is; a
    /// JPEG's EXIF thumbnail is about 160 px, too soft for the grid), otherwise decodes the
    /// photo itself. Never writes anything.
    nonisolated static func photoThumbnail(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let size = 360
        func make(always: Bool) -> CGImage? {
            let options: [CFString: Any] = [
                always ? kCGImageSourceCreateThumbnailFromImageAlways : kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: size,
                // Decoded now, on this thread, not when first drawn on the main thread.
                kCGImageSourceShouldCacheImmediately: true
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
        if let embedded = make(always: false), max(embedded.width, embedded.height) >= size * 2 / 3 { return embedded }
        return make(always: true)
    }

    nonisolated static func videoThumbnail(_ url: URL) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 360, height: 360)
        return try? await generator.image(at: .zero).image
    }
}
