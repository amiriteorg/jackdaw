import Foundation

/// The viewfinder level, worked out from gravity in the phone's own axes (x to the right of
/// the portrait screen, y up it, z out of the screen; 1 = one g).
///
/// Held up, it gives a horizon line; pointed at the floor or the ceiling, a two-axis level
/// for shooting documents and objects square on.
public enum Level {
    public enum Reading: Equatable, Sendable {
        /// `lineAngle`: how far to turn, clockwise in degrees, a line drawn across the portrait
        /// screen so it lies on the real horizon. `offLevel`: degrees from the nearest of
        /// portrait or landscape, signed.
        case horizon(lineAngle: Double, offLevel: Double)
        /// Degrees the phone tips from flat, to its right and towards its top.
        case flat(right: Double, top: Double)

        /// Degrees from level.
        public var error: Double {
            switch self {
            case .horizon(_, let off): abs(off)
            case .flat(let right, let top): hypot(right, top)
            }
        }
    }

    /// Below this tilt from flat the phone counts as pointing at the floor or the ceiling;
    /// above `flatLeave` as held up. The gap stops it flipping between the two.
    public static let flatEnter = 0.9
    public static let flatLeave = 0.82

    /// The reading for gravity; `wasFlat` is whether the previous reading was flat.
    public static func reading(x: Double, y: Double, z: Double, wasFlat: Bool = false) -> Reading? {
        let length = (x * x + y * y + z * z).squareRoot()
        guard length > 0.1 else { return nil }
        let (x, y, z) = (x / length, y / length, z / length)
        if abs(z) > (wasFlat ? flatLeave : flatEnter) {
            let degrees = { (value: Double) in asin(max(-1, min(1, value))) * 180 / .pi }
            return .flat(right: degrees(x), top: degrees(y))
        }
        let angle = atan2(x, -y) * 180 / .pi  // 0 upright, 90 rolled a quarter turn clockwise
        let off = angle - (angle / 90).rounded() * 90
        return .horizon(lineAngle: -angle, offLevel: off)
    }

    /// Whether a reading counts as level, with a little stickiness so it doesn't flicker (or
    /// tick the haptic) at the edge: 1° to become level, 1.5° to stop being level.
    public static func isLevel(_ reading: Reading, wasLevel: Bool) -> Bool {
        reading.error < (wasLevel ? 1.5 : 1.0)
    }

    /// Smooths raw gravity so the line glides rather than shivers with the hand.
    public struct Smoother: Sendable {
        public private(set) var value: (x: Double, y: Double, z: Double)?
        /// Weight of each new sample; 0.25 at 60 Hz settles in about a tenth of a second.
        public let weight: Double

        public init(weight: Double = 0.25) { self.weight = weight }

        public mutating func add(x: Double, y: Double, z: Double) -> (x: Double, y: Double, z: Double) {
            guard let last = value else {
                value = (x, y, z)
                return (x, y, z)
            }
            let next = (x: last.x + (x - last.x) * weight, y: last.y + (y - last.y) * weight, z: last.z + (z - last.z) * weight)
            value = next
            return next
        }
    }
}
