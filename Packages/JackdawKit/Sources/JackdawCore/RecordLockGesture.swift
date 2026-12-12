import Foundation

/// When a drag that starts on the shutter locks the recording under way.
///
/// Upward, far enough and mostly straight up, so a thumb resting on the shutter or sliding
/// sideways towards Mark or Dark never locks by accident.
public enum RecordLockGesture {
    /// Points upward the drag must travel.
    public static let distance: Double = 56

    /// `dx`, `dy`: the drag's translation in points (screen coordinates: up is negative).
    public static func locks(dx: Double, dy: Double) -> Bool {
        guard dx.isFinite, dy.isFinite else { return false }
        return -dy >= distance && abs(dx) <= -dy * 0.75
    }

    /// How far along the lock the drag is, 0…1, for the hint to follow the thumb.
    public static func progress(dy: Double) -> Double {
        guard dy.isFinite else { return 0 }
        return min(max(-dy / distance, 0), 1)
    }
}
