import Foundation

/// A time-of-day timecode, HH:MM:SS:FF, at a whole frame rate (non-drop frame).
///
/// The camera records at exactly 24, 25 or 30 frames per second, not 29.97, so frames
/// count plainly with no dropped numbers. The time is the phone's own clock: nothing checks
/// it against a reference, and the manifest says so.
public struct Timecode: Equatable, Sendable, CustomStringConvertible {
    public var hours: Int
    public var minutes: Int
    public var seconds: Int
    public var frames: Int
    public var rate: Int

    /// The timecode of the frame showing at `date`, in `timeZone`'s time of day.
    public init(timeOfDay date: Date, rate: Int, timeZone: TimeZone = .current) {
        let rate = max(1, rate)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
        // The reference date falls on a whole second, so this is the fraction of the second.
        let reference = date.timeIntervalSinceReferenceDate
        let fraction = reference - reference.rounded(.down)
        self.hours = parts.hour ?? 0
        self.minutes = parts.minute ?? 0
        self.seconds = parts.second ?? 0
        // A thousandth of a frame of slack: a date about 10⁹ s from the reference holds its
        // fraction only to about 10⁻⁷ s, and a frame boundary (x.6 s read as 0.59999…) must
        // still count as that frame.
        self.frames = min(rate - 1, max(0, Int(fraction * Double(rate) + 1e-3)))
        self.rate = rate
    }

    public var description: String { String(format: "%02d:%02d:%02d:%02d", hours, minutes, seconds, frames) }

    /// How VoiceOver should say it: to the second, as a clock (frames would be noise).
    public var spoken: String { String(format: "%02d:%02d:%02d", hours, minutes, seconds) }

    /// Signed with a recording: its first frame's timecode and where the time came from.
    /// `fromFirstFrame` is false when the first frame's capture time couldn't be read and the
    /// moment the recording reported starting stands in for it.
    public static func startSettings(at start: Date, rate: Int, timeZone: TimeZone = .current,
                                     fromFirstFrame: Bool) -> [String: String] {
        let code = Timecode(timeOfDay: start, rate: rate, timeZone: timeZone)
        let offset = timeZone.secondsFromGMT(for: start)
        let zone = String(format: "UTC%@%02d:%02d", offset < 0 ? "-" : "+", abs(offset) / 3600, abs(offset) / 60 % 60)
        let moment = fromFirstFrame ? "first frame's capture time" : "time the recording reported starting (first frame's time unavailable)"
        return [
            "start_timecode": "\(code) (\(code.rate) fps, non-drop frame)",
            "timecode_clock": "time of day, \(zone), from this iPhone's system clock, not checked against a time reference; \(moment)"
        ]
    }
}
