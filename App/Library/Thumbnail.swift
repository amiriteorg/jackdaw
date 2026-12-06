import AVFoundation
import JackdawKit
import QuickLookThumbnailing
import SwiftUI

/// A small preview of an evidence item, generated on demand from the signed original and
/// cached in memory only (no thumbnail files are written next to evidence).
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
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 160, height: 160),
                                                   scale: UIScreen.main.scale, representationTypes: .thumbnail)
        guard let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) else { return nil }
        cache.setObject(rep.uiImage, forKey: item.id as NSUUID)
        return rep.uiImage
    }

    func clear() { cache.removeAllObjects() }
}
