import Foundation

/// A self-timer or an intervalometer series of photos, and what each photo signs about it.
///
/// Every photo of a series is an ordinary capture, signed on its own; its manifest names the
/// series (an id shared by all its photos), its place in it, the interval and how many
/// photos were planned, so a missing photo shows as a gap.
public struct CaptureSeries: Equatable, Sendable {
    public enum Plan: Equatable, Sendable, Hashable {
        /// One photo after a countdown.
        case selfTimer(seconds: Int)
        /// A photo every `seconds`, `count` times or until stopped (nil).
        case interval(seconds: Int, count: Int?)
    }

    public let id: UUID
    public let plan: Plan

    public init(id: UUID = UUID(), plan: Plan) {
        self.id = id
        self.plan = plan
    }

    /// Self-timer lengths offered.
    public static let timerSeconds = [3, 10]
    /// Intervals offered, in seconds: seconds, then minutes.
    public static let intervals = [2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600]
    /// Photo counts offered; "until stopped" is offered beside them.
    public static let counts = [5, 10, 20, 50, 100, 250, 500]

    /// When photo `index` (from 1) is due, counted from the start: the first at once, then one
    /// per interval, each from the start rather than from the last photo, so slow saves
    /// don't make the series drift. Nil when the series has no such photo.
    public func due(_ index: Int) -> TimeInterval? {
        guard index >= 1 else { return nil }
        switch plan {
        case .selfTimer(let seconds): return index == 1 ? TimeInterval(seconds) : nil
        case .interval(let seconds, let count):
            if let count, index > count { return nil }
            return TimeInterval((index - 1) * seconds)
        }
    }

    /// The capture settings photo `index` (from 1) is signed with.
    public func settings(index: Int) -> [String: String] {
        switch plan {
        case .selfTimer(let seconds):
            return ["self_timer": "\(seconds) s"]
        case .interval(let seconds, let count):
            return [
                "series_id": id.uuidString.lowercased(),
                "series_index": "\(index)",
                "series_interval_s": "\(seconds)",
                "series_planned": count.map { "\($0)" } ?? "until stopped"
            ]
        }
    }

    /// An interval as people say it: "5 s", "2 min", "1 h".
    public static func label(seconds: Int) -> String {
        if seconds >= 3600, seconds % 3600 == 0 { return "\(seconds / 3600) h" }
        if seconds >= 60, seconds % 60 == 0 { return "\(seconds / 60) min" }
        return "\(seconds) s"
    }

    /// The same for VoiceOver: "5 seconds", "2 minutes".
    public static func spoken(seconds: Int) -> String {
        func unit(_ n: Int, _ one: String) -> String { "\(n) \(one)\(n == 1 ? "" : "s")" }
        if seconds >= 3600, seconds % 3600 == 0 { return unit(seconds / 3600, "hour") }
        if seconds >= 60, seconds % 60 == 0 { return unit(seconds / 60, "minute") }
        return unit(seconds, "second")
    }
}
