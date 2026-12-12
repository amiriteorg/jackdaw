import CoreGraphics
import Foundation

/// A small least-recently-used cache bounded by entry count and by total cost (bytes).
///
/// The viewer keeps a few screen-sized photos decoded around the one showing. Neither bound
/// alone is enough: a count lets a run of 48 MP panoramas take hundreds of megabytes, and a
/// byte budget alone lets a run of tiny images keep every one. Not thread-safe; its owner
/// keeps it on one actor.
public struct BoundedCache<Key: Hashable, Value> {
    public let countLimit: Int
    public let costLimit: Int
    private var entries: [Key: (value: Value, cost: Int)] = [:]
    /// Least recently used first.
    private var order: [Key] = []
    public private(set) var totalCost = 0

    public init(countLimit: Int, costLimit: Int) {
        self.countLimit = max(countLimit, 0)
        self.costLimit = max(costLimit, 0)
    }

    public var count: Int { entries.count }
    public var keys: [Key] { order }

    /// The value, now the most recently used.
    public mutating func value(for key: Key) -> Value? {
        guard let entry = entries[key] else { return nil }
        touch(key)
        return entry.value
    }

    /// The value without changing what is evicted next.
    public func peek(_ key: Key) -> Value? { entries[key]?.value }

    /// Stores `value`, then evicts the least recently used entries until both bounds hold.
    /// A value costing more than the whole budget is not kept.
    public mutating func insert(_ value: Value, for key: Key, cost: Int) {
        remove(key)
        let cost = max(cost, 0)
        guard cost <= costLimit, countLimit > 0 else { return }
        entries[key] = (value, cost)
        order.append(key)
        totalCost += cost
        while entries.count > countLimit || totalCost > costLimit, let oldest = order.first {
            remove(oldest)
        }
    }

    public mutating func remove(_ key: Key) {
        guard let entry = entries.removeValue(forKey: key) else { return }
        totalCost -= entry.cost
        order.removeAll { $0 == key }
    }

    public mutating func removeAll() {
        entries.removeAll()
        order.removeAll()
        totalCost = 0
    }

    private mutating func touch(_ key: Key) {
        order.removeAll { $0 == key }
        order.append(key)
    }
}

/// Which pages the viewer decodes ahead, nearest first: the next one (the usual direction),
/// the previous one, then the one after next.
public enum ViewerPrefetch {
    public static func neighbours(of index: Int, count: Int) -> [Int] {
        guard count > 0, (0..<count).contains(index) else { return [] }
        return [index + 1, index - 1, index + 2].filter { (0..<count).contains($0) }
    }
}

/// The swipe down that closes the viewer: the photo follows the finger and shrinks while the
/// background fades, and letting go far enough down, or flicking down, closes it.
public enum ViewerDismiss {
    /// Fraction of the screen height to drag before letting go closes the viewer.
    public static let distanceFraction: Double = 0.2
    /// Points per second downward that close it whatever the distance.
    public static let flickVelocity: Double = 800
    /// The smallest the photo gets while dragged.
    public static let minimumScale: Double = 0.6

    /// 0 at rest, 1 a full screen height down. Upward drags count as 0.
    public static func progress(dy: Double, height: Double) -> Double {
        guard dy.isFinite, height.isFinite, height > 0 else { return 0 }
        return min(max(dy / height, 0), 1)
    }

    /// How much the photo shrinks while dragged: 1 at rest, down to `minimumScale`.
    public static func scale(dy: Double, height: Double) -> Double {
        1 - (1 - minimumScale) * progress(dy: dy, height: height)
    }

    /// The black background's opacity: fades out over the first half of the screen.
    public static func backgroundOpacity(dy: Double, height: Double) -> Double {
        max(0, 1 - progress(dy: dy, height: height) * 2)
    }

    /// Whether letting go closes the viewer. A flick upward never does, even from far down.
    public static func closes(dy: Double, velocityY: Double, height: Double) -> Bool {
        guard dy.isFinite, velocityY.isFinite, height.isFinite, height > 0 else { return false }
        if velocityY < -flickVelocity / 2 { return false }
        return dy >= height * distanceFraction || (dy > 0 && velocityY >= flickVelocity)
    }

    /// Whether a drag that has just started is the dismiss gesture rather than a swipe to the
    /// next page: downward and more down than sideways.
    public static func starts(dx: Double, dy: Double) -> Bool {
        guard dx.isFinite, dy.isFinite else { return false }
        return dy > 0 && dy > abs(dx)
    }
}

/// Sizes for showing a photo on screen.
public enum ViewerZoom {
    /// The pixel size of `image` (pixels) fitted inside `bounds` (points) at `scale` pixels per
    /// point: what a screen-sized decode needs, never more than the photo has.
    public static func fitPixels(image: CGSize, bounds: CGSize, scale: Double) -> CGSize {
        guard image.width > 0, image.height > 0, bounds.width > 0, bounds.height > 0, scale > 0 else { return .zero }
        let fit = min(bounds.width * scale / image.width, bounds.height * scale / image.height, 1)
        return CGSize(width: (image.width * fit).rounded(.up), height: (image.height * fit).rounded(.up))
    }

    /// The longest side to ask ImageIO for, to fit the photo on screen.
    public static func screenMaxPixel(image: CGSize, bounds: CGSize, scale: Double) -> Int {
        let size = fitPixels(image: image, bounds: bounds, scale: scale)
        return Int(max(size.width, size.height))
    }

    /// Whether the photo, zoomed by `zoom` from fitting `bounds`, shows more pixels than the
    /// decoded image has (by more than a quarter), so a sharper decode is worth it.
    public static func needsDetail(zoom: Double, fittedPoints: CGSize, scale: Double, decodedPixels: CGSize) -> Bool {
        guard zoom.isFinite, zoom > 1, decodedPixels.width > 0 else { return false }
        return fittedPoints.width * zoom * scale > decodedPixels.width * 1.25
    }

    /// The rectangle, in the zoomed view's content coordinates, to zoom to so `point` ends up
    /// centred at `zoom`, kept inside the content where it can be.
    public static func rect(around point: CGPoint, bounds: CGSize, zoom: Double) -> CGRect {
        guard zoom > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        let size = CGSize(width: bounds.width / zoom, height: bounds.height / zoom)
        return CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height)
    }

    /// `content` (an aspect ratio, width over height) fitted and centred in `bounds`.
    public static func fitRect(aspect: Double, in bounds: CGRect) -> CGRect {
        guard aspect.isFinite, aspect > 0, bounds.width > 0, bounds.height > 0 else { return bounds }
        let width = min(bounds.width, bounds.height * aspect)
        let height = width / aspect
        return CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
    }
}
