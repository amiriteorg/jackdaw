import Foundation

/// Where an item's place on the timeline comes from, said plainly.
///
/// A capture's time is always the phone's own clock, which anyone can set. A trusted
/// timestamp is a separate fact: a timestamp server countersigned the signature, which shows
/// the file existed by the time it was signed. The two are the same moment for a capture
/// signed at once, and not for one taken from the lock screen and signed after the next
/// unlock, so the gap is said when it matters.
public enum ClockSource: Equatable, Sendable {
    /// The library records a trusted timestamp, added when the file was signed,
    /// `signedAfter` seconds after the capture time.
    case trustedTimestamp(signedAfter: TimeInterval)
    /// No trusted timestamp: the time is the phone's clock and nothing else.
    case phoneClock
    /// A copy: its time is when the copy was made, not when anything was captured.
    case copyMade

    /// Signing this long after the capture time is worth saying.
    public static let signingDelayWorthSaying: TimeInterval = 120

    public init(_ item: EvidenceItem) {
        if item.derivedFrom != nil {
            self = .copyMade
        } else if item.signature.timestamped {
            self = .trustedTimestamp(signedAfter: max(0, item.signature.signedAt.timeIntervalSince(item.createdAt)))
        } else {
            self = .phoneClock
        }
    }

    public var isTrusted: Bool {
        if case .trustedTimestamp = self { return true }
        return false
    }

    /// A short label for the item's row.
    public var label: String {
        switch self {
        case .trustedTimestamp(let after) where after >= Self.signingDelayWorthSaying:
            "Trusted timestamp, \(CaptureTimeline.duration(after)) later"
        case .trustedTimestamp: "Trusted timestamp"
        case .phoneClock: "Phone clock only"
        case .copyMade: "Copy, made then"
        }
    }
}

/// Which items the timeline shows.
public struct TimelineFilter: Equatable, Sendable {
    /// nil: every folder.
    public var folder: String?
    /// nil: every kind.
    public var kind: EvidenceItem.Kind?
    /// Copies are left out by default: their time is when they were made.
    public var includeCopies: Bool

    public init(folder: String? = nil, kind: EvidenceItem.Kind? = nil, includeCopies: Bool = false) {
        self.folder = folder
        self.kind = kind
        self.includeCopies = includeCopies
    }

    public func includes(_ item: EvidenceItem) -> Bool {
        (folder == nil || item.folder == folder) && (kind == nil || item.kind == kind)
            && (includeCopies || item.derivedFrom == nil)
    }
}

/// Captures laid out on a vertical time axis, oldest first: grouped by day, with long
/// stretches without captures folded into a gap line, so a whole case fits on screen and
/// zooming in spreads a few minutes over the screen.
public enum CaptureTimeline {
    /// One capture on the axis. `duration` draws a recording's length along the axis.
    public struct Point: Hashable, Sendable {
        public var id: UUID
        public var date: Date
        public var duration: TimeInterval

        public init(id: UUID, date: Date, duration: TimeInterval? = nil) {
            self.id = id
            self.date = date
            self.duration = max(0, duration ?? 0)
        }

        public var end: Date { date.addingTimeInterval(duration) }
    }

    /// A stretch with no captures, from the end of one to the start of the next.
    public struct Gap: Hashable, Sendable {
        public var from: Date
        public var to: Date
        public var length: TimeInterval { to.timeIntervalSince(from) }
    }

    /// One calendar day's captures, oldest first.
    public struct Day: Hashable, Sendable {
        public var start: Date
        public var points: [Point]
    }

    /// A tick on the axis with its distance from the top of its span, in points.
    public struct Tick: Hashable, Sendable {
        public var date: Date
        public var y: Double
    }

    /// A capture in a span: `y` is where its time falls on the axis, `labelY` where its row
    /// sits, pushed down when captures are too close for their rows to fit.
    public struct Mark: Hashable, Sendable {
        public var point: Point
        public var y: Double
        public var labelY: Double
        /// Length of the recording along the axis, in points.
        public var extent: Double
    }

    /// A continuous piece of the axis: captures close enough together to be drawn at scale.
    public struct Span: Hashable, Sendable {
        public var start: Date
        public var end: Date
        public var height: Double
        public var marks: [Mark]
        public var ticks: [Tick]
    }

    public enum Row: Hashable, Sendable {
        case day(start: Date, count: Int)
        case gap(Gap)
        case span(Span)
    }

    /// Days in order, oldest first, each with its captures oldest first.
    public static func days(_ points: [Point], calendar: Calendar = .current) -> [Day] {
        let groups = Dictionary(grouping: points) { calendar.startOfDay(for: $0.date) }
        return groups.keys.sorted().map { Day(start: $0, points: groups[$0]!.sorted(by: earlier)) }
    }

    /// Stretches of at least `minimum` seconds between the end of one capture (a recording
    /// runs for its length) and the start of the next. Overlapping captures leave no gap.
    public static func gaps(_ points: [Point], atLeast minimum: TimeInterval) -> [Gap] {
        var gaps: [Gap] = []
        var reach: Date?
        for point in points.sorted(by: earlier) {
            if let reach, point.date.timeIntervalSince(reach) >= minimum {
                gaps.append(Gap(from: reach, to: point.date))
            }
            reach = max(reach ?? point.end, point.end)
        }
        return gaps
    }

    /// Lays the captures out at `scale` points per second. A stretch without captures that
    /// would take more than `foldAbove` points is folded into a gap row; each row of a
    /// capture is `rowHeight` tall; ticks are at least `tickSpacing` apart.
    public static func layout(_ points: [Point], scale: Double, calendar: Calendar = .current,
                              rowHeight: Double = 56, foldAbove: Double = 96, tickSpacing: Double = 44) -> [Row] {
        guard scale > 0 else { return [] }
        let foldSeconds = foldAbove / scale
        var rows: [Row] = []
        var reach: Date?
        for day in days(points, calendar: calendar) {
            if let reach, let first = day.points.first, first.date > reach {
                rows.append(.gap(Gap(from: reach, to: first.date)))
            }
            rows.append(.day(start: day.start, count: day.points.count))
            var run: [Point] = []
            var runReach: Date?
            for point in day.points {
                if let r = runReach, point.date.timeIntervalSince(r) > foldSeconds {
                    rows.append(.span(span(run, scale: scale, rowHeight: rowHeight, tickSpacing: tickSpacing, calendar: calendar)))
                    rows.append(.gap(Gap(from: r, to: point.date)))
                    run = []
                    runReach = nil
                }
                run.append(point)
                runReach = max(runReach ?? point.end, point.end)
            }
            if !run.isEmpty {
                rows.append(.span(span(run, scale: scale, rowHeight: rowHeight, tickSpacing: tickSpacing, calendar: calendar)))
            }
            if let r = runReach { reach = max(reach ?? r, r) }
        }
        return rows
    }

    static func span(_ points: [Point], scale: Double, rowHeight: Double, tickSpacing: Double, calendar: Calendar) -> Span {
        let start = points[0].date
        let end = points.map(\.end).max() ?? start
        var marks: [Mark] = []
        var nextFree = 0.0
        for point in points {
            let y = point.date.timeIntervalSince(start) * scale
            let labelY = max(y, nextFree)
            marks.append(Mark(point: point, y: y, labelY: labelY, extent: point.duration * scale))
            nextFree = labelY + rowHeight
        }
        let height = max(end.timeIntervalSince(start) * scale, nextFree)
        // Ticks run to the bottom of the span's drawn height, which can outlast its captures.
        let ticks = ticks(from: start, through: start.addingTimeInterval(height / scale), scale: scale,
                          spacing: tickSpacing, calendar: calendar)
        return Span(start: start, end: end, height: height, marks: marks, ticks: ticks)
    }

    /// Tick steps, in seconds: a minute up to half a day.
    public static let tickSteps: [TimeInterval] = [60, 120, 300, 600, 900, 1800, 3600, 7200, 10800, 21600, 43200]

    /// The finest step whose ticks are at least `spacing` points apart; nil when even the
    /// coarsest would crowd (the axis is then shown by its day and gap rows alone).
    public static func tickStep(scale: Double, spacing: Double) -> TimeInterval? {
        tickSteps.first { $0 * scale >= spacing }
    }

    /// Ticks on whole steps of local time (counted from midnight, so a half-hour time zone
    /// still ticks on the hour), between `start` and `end`.
    public static func ticks(from start: Date, through end: Date, scale: Double, spacing: Double,
                             calendar: Calendar = .current) -> [Tick] {
        guard let step = tickStep(scale: scale, spacing: spacing), end > start else { return [] }
        let midnight = calendar.startOfDay(for: start)
        var t = (start.timeIntervalSince(midnight) / step).rounded(.up) * step
        var ticks: [Tick] = []
        while true {
            let date = midnight.addingTimeInterval(t)
            if date > end { break }
            ticks.append(Tick(date: date, y: date.timeIntervalSince(start) * scale))
            t += step
        }
        return ticks
    }

    /// Zoom limits in points per second. Closest: a minute spans 150 points, so captures a
    /// few seconds apart separate. Farthest: four weeks fit in 400 points.
    public static let closestScale = 2.5
    public static let farthestScale = 400.0 / (28 * 86400)

    /// The scale that fits everything from the first capture to the end of the last into
    /// `height` points (folded gaps aside), within the zoom limits.
    public static func fittingScale(_ points: [Point], height: Double) -> Double {
        guard let first = points.map(\.date).min(), let last = points.map(\.end).max() else { return closestScale }
        let span = max(last.timeIntervalSince(first), 60)
        return min(closestScale, max(farthestScale, height / span))
    }

    /// "4 h 12 min", "3 days 2 h", "45 s": a length in plain words, two units at most.
    public static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        let days = total / 86400, hours = total % 86400 / 3600, minutes = total % 3600 / 60, secs = total % 60
        if days > 0 { return hours > 0 ? "\(days) day\(days == 1 ? "" : "s") \(hours) h" : "\(days) day\(days == 1 ? "" : "s")" }
        if hours > 0 { return minutes > 0 ? "\(hours) h \(minutes) min" : "\(hours) h" }
        if minutes > 0 { return secs > 0 && minutes < 10 ? "\(minutes) min \(secs) s" : "\(minutes) min" }
        return "\(secs) s"
    }

    private static func earlier(_ a: Point, _ b: Point) -> Bool {
        a.date == b.date ? a.id.uuidString < b.id.uuidString : a.date < b.date
    }
}
