import Foundation

/// How the light on the glass moves as the phone tilts: the sheen and the rim are lit from
/// above, so as the phone rolls the light stays a little nearer the world's "up", and as it
/// tips back the sheen reaches a little further down. Kept to a few degrees: the light should
/// be noticed only by someone looking for it.
public enum CatchLight {
    /// The furthest the light turns, either way.
    public static let maxDegrees = 4.0
    /// The furthest the sheen moves up or down, as a fraction of the shape's height.
    public static let maxLift = 0.03

    public struct Tilt: Equatable, Sendable {
        /// How far the light's source has moved from the top of the screen: toward the left
        /// edge when positive, the right when negative.
        public var degrees: Double
        /// Shift of the gradient down the shape (positive) or up.
        public var lift: Double

        public init(degrees: Double, lift: Double) {
            self.degrees = degrees
            self.lift = lift
        }

        public static let level = Tilt(degrees: 0, lift: 0)

        /// Whether `other` differs enough to redraw: a twentieth of a degree is invisible.
        public func differs(from other: Tilt) -> Bool {
            abs(degrees - other.degrees) > 0.05 || abs(lift - other.lift) > 0.0005
        }
    }

    /// The tilt for a smoothed gravity reading in the device frame (x right, y up the
    /// screen, z out of it; g = 1).
    public static func tilt(gravityX x: Double, gravityY y: Double, gravityZ z: Double) -> Tilt {
        guard x.isFinite, y.isFinite, z.isFinite else { return .level }
        // Rolled clockwise, gravity leans to +x and the world's up moves toward the screen's
        // upper left: the light follows it. Full turn at half a g (30° of roll).
        let roll = min(max(x / 0.5, -1), 1)
        // Facing: 0 held upright, 1 lying face up. Neutral at a reading angle (about 30° back).
        let facing = min(max(-z, 0), 1)
        let lift = min(max((facing - 0.5) * 0.06, -maxLift), maxLift)
        return Tilt(degrees: roll * maxDegrees, lift: lift)
    }

    /// Start and end of a top-lit linear gradient, in unit coordinates of a `width` × `height`
    /// shape, turned by `tilt.degrees` in real points (unit space stretches with the shape, so
    /// a wide card needs a smaller x shift than a tall one for the same angle).
    public static func points(for tilt: Tilt, width: Double, height: Double) -> (start: (x: Double, y: Double), end: (x: Double, y: Double)) {
        guard width > 0, height > 0 else { return ((0.5, 0), (0.5, 1)) }
        let degrees = min(max(tilt.degrees, -maxDegrees), maxDegrees)
        let lift = min(max(tilt.lift, -maxLift), maxLift)
        // Down the shape the gradient runs `height`; across, it runs height · tan θ.
        let dx = 0.5 * tan(degrees * .pi / 180) * height / width
        return ((0.5 - dx, lift), (0.5 + dx, 1 + lift))
    }
}
