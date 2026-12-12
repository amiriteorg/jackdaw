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

    /// The lens to be on mid-pinch, for cameras that switch physical lenses themselves. It
    /// moves to a longer lens as soon as the zoom reaches it, and back to a shorter one only
    /// 3% below the current lens's own zoom, so a hand resting on a boundary doesn't flick
    /// between two lenses.
    public static func pinchLens(zoom: Double, current: Lens, lenses: [Lens]) -> Lens {
        guard let best = plan(zoom: zoom, lenses: lenses)?.lens, best != current else { return current }
        if best.factor > current.factor { return best }
        return zoom <= current.factor * 0.97 ? best : current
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
    /// The zooms the Camera Control steps through, smallest first: each of `marks` (the
    /// lenses and 2×) exactly, the ends of `range`, and round stops about 1.4× apart between
    /// them (0.7, 1.5, 3, 5, 7, 10, 15…), each reading as a different label. Finer steps
    /// (a stop every tenth) meant swiping through dozens of detents to change lens.
    public static func controlStops(range: ClosedRange<Double>, marks: [Double]) -> [Double] {
        // Round stops about 1.4× apart, so each detent is a similar change in framing and a
        // short swipe crosses the whole range, as the Camera app's zoom does.
        let round: [Double] = [0.5, 0.7, 1, 1.5, 2, 3, 4, 5, 7, 10, 15, 20, 25, 30, 40, 50, 70, 100]
        let lenses = marks.filter(range.contains)
        // A round stop within 15% of a lens gives way to it (no 7× beside an 8× lens).
        let near = { (stop: Double) in lenses.contains { max(stop, $0) / min(stop, $0) < 1.15 } }
        var stops = [range.lowerBound, range.upperBound] + lenses
        stops += round.filter { $0 > range.lowerBound && $0 < range.upperBound && !near($0) }
        // The ends stay exact; a round stop crowding an end gives way to it too.
        stops = stops.filter { stop in
            stop == range.lowerBound || stop == range.upperBound || lenses.contains(stop)
                || (stop / range.lowerBound >= 1.15 && range.upperBound / stop >= 1.15)
        }
        // One stop per label; a mark wins over a step that reads the same.
        var byLabel: [String: Double] = [:]
        for stop in stops.sorted() {
            let key = label(stop)
            if let kept = byLabel[key], marks.contains(kept) { continue }
            byLabel[key] = stop
        }
        return byLabel.values.sorted()
    }

    public static func label(_ zoom: Double) -> String {
        if abs(zoom - zoom.rounded()) < 0.05 { return String(Int(zoom.rounded())) }
        if zoom < 1 { return String(format: ".%d", Int((zoom * 10).rounded())) }
        return String(format: "%.1f", zoom)
    }
}

/// Zoom on a virtual camera (the multi-lens device that switches between its lenses as the
/// zoom changes, as the Camera app does). Its zoom factor 1 is its widest lens; each next
/// lens takes over at a switch-over factor. Zoom here is against the main (Wide) lens, as
/// in ``ZoomPlanner``.
public struct VirtualZoom: Equatable, Sendable {
    /// Device zoom factor at which each lens after the first takes over: [2, 6] for
    /// ultra wide, wide and a 3× telephoto.
    public let switchOvers: [Double]
    /// Index of the main (Wide) lens among the device's lenses, widest first.
    public let wideIndex: Int
    /// Largest device zoom factor.
    public let maxDeviceZoom: Double

    public init?(switchOvers: [Double], wideIndex: Int, maxDeviceZoom: Double) {
        guard wideIndex >= 0, wideIndex <= switchOvers.count, zip(switchOvers, switchOvers.dropFirst()).allSatisfy({ $0 < $1 }),
              switchOvers.allSatisfy({ $0 > 1 }), maxDeviceZoom >= 1 else { return nil }
        self.switchOvers = switchOvers
        self.wideIndex = wideIndex
        self.maxDeviceZoom = maxDeviceZoom
    }

    /// Device factor at which lens `index` takes over (1 for the widest).
    func deviceFactor(ofLens index: Int) -> Double { index == 0 ? 1 : switchOvers[index - 1] }

    /// The zoom (against the main lens) at device factor 1: 0.5 with an ultra wide.
    public var baseZoom: Double { 1 / deviceFactor(ofLens: wideIndex) }

    /// The zoom range: from the widest lens to the longest lens with 5× digital, within
    /// what the device allows.
    public var range: ClosedRange<Double> {
        let longest = deviceFactor(ofLens: switchOvers.count) * ZoomPlanner.digitalCap
        return baseZoom...(min(longest, maxDeviceZoom) * baseZoom)
    }

    public func deviceZoom(for zoom: Double) -> Double {
        min(max(zoom, range.lowerBound), range.upperBound) / baseZoom
    }

    public func zoom(forDevice factor: Double) -> Double { factor * baseZoom }

    /// Which lens (index, widest first) the device uses at a device factor.
    public func lensIndex(forDevice factor: Double) -> Int {
        switchOvers.lastIndex { factor >= $0 * 0.999 }.map { $0 + 1 } ?? 0
    }

    /// The zoom range on one lens, when the device is held to it (while recording): from that
    /// lens's own field of view to 5× digital on it.
    public func range(onLens index: Int) -> ClosedRange<Double> {
        let own = deviceFactor(ofLens: index)
        return zoom(forDevice: own)...zoom(forDevice: min(own * ZoomPlanner.digitalCap, maxDeviceZoom))
    }
}

/// The zoom as a dial: the zoom range laid out across `width` points on a log scale, so each
/// doubling takes the same distance and the zoom stops sit where they read.
public struct ZoomDial: Equatable, Sendable {
    public let range: ClosedRange<Double>
    public let width: Double

    public init(range: ClosedRange<Double>, width: Double) {
        self.range = range
        self.width = width
    }

    private var span: Double { log2(range.upperBound / range.lowerBound) }

    /// Where `zoom` sits, 0 (widest) to `width` (longest).
    public func position(of zoom: Double) -> Double {
        guard span > 0, range.lowerBound > 0 else { return 0 }
        let clamped = min(max(zoom, range.lowerBound), range.upperBound)
        return log2(clamped / range.lowerBound) / span * width
    }

    /// The zoom at a position along the dial.
    public func zoom(at position: Double) -> Double {
        guard width > 0 else { return range.lowerBound }
        // The ends exactly, so the end of the dial is the end of the range.
        if position >= width { return range.upperBound }
        if position <= 0 { return range.lowerBound }
        return range.lowerBound * pow(2, position / width * span)
    }

    /// The zoom after a drag of `distance` points that began at `start`: right zooms in, as
    /// the stops read left to right, and the mark under the finger stays under it.
    public func dragged(from start: Double, by distance: Double) -> Double {
        zoom(at: position(of: start) + distance)
    }
}
