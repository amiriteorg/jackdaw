import ImageIO
import JackdawKit
import Observation
import UIKit

/// Screen-sized photos for the viewer, decoded off the main thread with ImageIO and kept in a
/// small cache bounded by count and bytes. The viewer owns one; closing it lets it all go.
///
/// The photo showing is decoded first, then its neighbours one at a time, so a swipe usually
/// lands on a photo that is already sharp.
@MainActor @Observable
final class ViewerImages {
    /// What the cache holds, for pages to show. Observed, so a page swiped into view picks up
    /// a decode that finished while it was off screen.
    private(set) var ready: [UUID: UIImage] = [:]
    @ObservationIgnored private var cache = BoundedCache<UUID, UIImage>(countLimit: 7, costLimit: 160 << 20)
    @ObservationIgnored private var prefetches: [UUID: Task<UIImage?, Never>] = [:]
    @ObservationIgnored private var prefetchRun: Task<Void, Never>?
    /// The viewer's size in points and pixels per point, for the size to decode at.
    @ObservationIgnored var bounds = CGSize(width: 402, height: 874)
    @ObservationIgnored var scale: CGFloat = 3

    /// Decodes the photo now unless it is cached or already being decoded. Skipped if the
    /// caller is cancelled (swiped on) before a decode slot is free.
    func load(_ id: UUID, url: URL) async {
        if cache.value(for: id) != nil { return }
        if let pending = prefetches[id] { _ = await pending.value; return }
        let bounds = bounds, scale = scale
        guard let image = await MediaWorkGate.viewer.run({ ScreenImage.decode(url, fitting: bounds, scale: scale) }) else { return }
        store(image, for: id)
    }

    /// Decodes `targets` ahead, nearest first, one at a time. A new call replaces the queue;
    /// a decode under way finishes and is kept.
    func prefetch(_ targets: [(id: UUID, url: URL)]) {
        prefetchRun?.cancel()
        let bounds = bounds, scale = scale
        prefetchRun = Task { [weak self] in
            for target in targets {
                guard !Task.isCancelled, let self else { return }
                if self.cache.peek(target.id) != nil || self.prefetches[target.id] != nil { continue }
                let task = Task.detached(priority: .utility) { ScreenImage.decode(target.url, fitting: bounds, scale: scale) }
                self.prefetches[target.id] = task
                let image = await task.value
                self.prefetches[target.id] = nil
                if let image { self.store(image, for: target.id) }
            }
        }
    }

    func clear() {
        prefetchRun?.cancel()
        cache.removeAll()
        ready = [:]
    }

    private func store(_ image: UIImage, for id: UUID) {
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        cache.insert(image, for: id, cost: cost)
        var shown: [UUID: UIImage] = [:]
        for key in cache.keys { shown[key] = cache.peek(key) }
        ready = shown
    }
}

/// Decoding photos for the screen. Call off the main actor.
enum ScreenImage {
    /// The photo at the size it fills `bounds` (points) at `scale`, never more than the photo
    /// has. A RAW's embedded preview is used when it is big enough, so a RAW isn't developed
    /// just to be looked at.
    static func decode(_ url: URL, fitting bounds: CGSize, scale: CGFloat) -> UIImage? {
        let started = ContinuousClock.now
        defer { PerfLog.duration("decode screen \(url.pathExtension)", .now - started) }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        var maxPixel = ViewerZoom.screenMaxPixel(image: pixelSize(source), bounds: bounds, scale: scale)
        if maxPixel <= 0 { maxPixel = Int(max(bounds.width, bounds.height) * scale) }
        return thumbnail(source, maxPixel: maxPixel)
    }

    /// At most `maxPixel` on the long side: the sharper decode for a photo zoomed in.
    static func decode(_ url: URL, maxPixel: Int) -> UIImage? {
        let started = ContinuousClock.now
        defer { PerfLog.duration("decode detail \(url.pathExtension)", .now - started) }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return make(source, maxPixel: maxPixel, always: true).map(prepared)
    }

    private static func thumbnail(_ source: CGImageSource, maxPixel: Int) -> UIImage? {
        // A photo without an embedded preview is decoded here; one with a preview at least
        // nearly the size needed (a DNG's) uses it.
        if let embedded = make(source, maxPixel: maxPixel, always: false),
           max(embedded.width, embedded.height) >= maxPixel * 9 / 10 {
            return prepared(embedded)
        }
        return make(source, maxPixel: maxPixel, always: true).map(prepared)
    }

    private static func make(_ source: CGImageSource, maxPixel: Int, always: Bool) -> CGImage? {
        let options: [CFString: Any] = [
            always ? kCGImageSourceCreateThumbnailFromImageAlways : kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Converted here to what the screen draws, so the main thread doesn't do it the first
    /// time the photo is shown (a RAW decodes to a format the display can't use directly).
    static func prepared(_ image: CGImage) -> UIImage {
        let ui = UIImage(cgImage: image)
        return ui.preparingForDisplay() ?? ui
    }

    /// The photo's size upright, in pixels.
    static func pixelSize(_ source: CGImageSource) -> CGSize {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return .zero }
        let orientation = properties[kCGImagePropertyOrientation] as? UInt32 ?? 1
        // EXIF orientations 5–8 are turned a quarter.
        return orientation >= 5 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }
}
