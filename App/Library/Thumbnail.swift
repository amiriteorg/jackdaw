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
        ZStack {
            Rectangle().fill(Color(white: 0.14))
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else if let item {
                Image(systemName: Self.symbol(item.kind)).font(.system(size: 18)).foregroundStyle(.white.opacity(0.7))
            } else {
                Image(systemName: "tray").font(.system(size: 18)).foregroundStyle(.white.opacity(0.6))
            }
        }
        .task(id: item?.id) {
            image = nil
            guard let item, item.kind != .audio else { return }
            image = await ThumbnailCache.shared.image(for: item, url: model.mediaURL(for: item))
        }
    }

    static func symbol(_ kind: EvidenceItem.Kind) -> String {
        switch kind {
        case .photo: "photo"
        case .video: "video"
        case .audio: "waveform"
        }
    }
}

@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSUUID, UIImage>()

    func image(for item: EvidenceItem, url: URL) async -> UIImage? {
        if let hit = cache.object(forKey: item.id as NSUUID) { return hit }
        let kind = item.kind
        let cgImage: CGImage? = await Task.detached {
            switch kind {
            case .photo: return Self.photoThumbnail(url)
            case .video: return await Self.videoThumbnail(url)
            case .audio: return nil
            }
        }.value
        guard let cgImage else { return nil }
        let image = UIImage(cgImage: cgImage)
        cache.setObject(image, forKey: item.id as NSUUID)
        return image
    }

    func clear() { cache.removeAllObjects() }

    /// Uses the preview embedded in a DNG or JPEG when there is one; never writes anything.
    nonisolated static func photoThumbnail(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 240,
            kCGImageSourceShouldCacheImmediately: false
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    nonisolated static func videoThumbnail(_ url: URL) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 240, height: 240)
        return try? await generator.image(at: .zero).image
    }
}
