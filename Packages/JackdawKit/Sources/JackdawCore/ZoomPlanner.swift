import Foundation

/// Picks the physical lens and the digital zoom on it for a zoom level, measured against the
/// main (Wide) lens: 0.5 is the ultra wide, 1 the main lens, 4 a 4× telephoto.
///
/// It always prefers optics: the longest lens that reaches the zoom, cropping digitally only
/// for what that lens can't do. The camera keeps to one physical lens at a time, so switching
/// lenses is a deliberate change, never a silent fusion of two.
public enum ZoomPlanner {
    public struct Lens: Equatable, Sendable {
        public let id: String
        /// Field of view relative to the main lens (0.5, 1, 4…).
        public let factor: Double
        /// Largest digital zoom this lens allows on top of its own.
        public let maxDigital: Double

        public init(id: String, factor: Double, maxDigital: Double) {
            self.id = id
            self.factor = factor
            self.maxDigital = maxDigital
        }
    }

    public struct Plan: Equatable, Sendable {
        public let lens: Lens
        /// The zoom to set on that lens (1 = none).
        public let deviceZoom: Double
        /// What the user gets, against the main lens.
        public var zoom: Double { lens.factor * deviceZoom }
        public var isDigital: Bool { deviceZoom > 1.001 }
    }

    /// Digital zoom beyond this only magnifies blur; the Camera app stops around here too.
    public static let digitalCap = 5.0

    /// The zoom range the lenses cover.
    public static func range(_ lenses: [Lens]) -> ClosedRange<Double> {
        guard let shortest = lenses.min(by: { $0.factor < $1.factor }),
              let longest = lenses.max(by: { $0.factor < $1.factor }) else { return 1...1 }
        return shortest.factor...(longest.factor * min(longest.maxDigital, digitalCap))
    }

    /// The lens and digital zoom for `zoom`, clamped to what the lenses can do.
    public static func plan(zoom: Double, lenses: [Lens]) -> Plan? {
        guard !lenses.isEmpty else { return nil }
        let wanted = min(max(zoom, range(lenses).lowerBound), range(lenses).upperBound)
        // A hair of tolerance so 2.995 reads as the 3× lens rather than a 2.99× crop.
        let lens = lenses.filter { $0.factor <= wanted * 1.002 }.max { $0.factor < $1.factor }
            ?? lenses.min { $0.factor < $1.factor }!
        let device = min(max(wanted / lens.factor, 1), min(lens.maxDigital, digitalCap))
        return Plan(lens: lens, deviceZoom: device)
    }

    /// The same, without changing lens (while recording, a lens change would cut the take).
    public static func plan(zoom: Double, on lens: Lens) -> Plan {
        Plan(lens: lens, deviceZoom: min(max(zoom / lens.factor, 1), min(lens.maxDigital, digitalCap)))
    }

    /// Quick zoom stops: every lens, plus 2× from the main lens when no lens sits near 2×.
    public static func stops(_ lenses: [Lens]) -> [Double] {
        var stops = lenses.map(\.factor)
        if let main = lenses.first(where: { abs($0.factor - 1) < 0.01 }), main.maxDigital >= 2,
           !stops.contains(where: { abs($0 - 2) < 0.5 }) {
            stops.append(2)
        }
        return stops.sorted()
    }

    /// "0.5", "1", "2.6" — how the zoom is written on its button.
    public static func label(_ zoom: Double) -> String {
        if abs(zoom - zoom.rounded()) < 0.05 { return String(Int(zoom.rounded())) }
        if zoom < 1 { return String(format: ".%d", Int((zoom * 10).rounded())) }
        return String(format: "%.1f", zoom)
    }
}
