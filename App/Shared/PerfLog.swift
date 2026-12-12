import Foundation
import os
import QuartzCore

/// Debug timings for the library and viewer, with `-JackdawPerfLog`: how long from a tap to
/// the first picture, from a swipe to the next one, each decode, and the frames the main
/// thread dropped while the viewer or grid was showing. Read them with
/// `log show --predicate 'subsystem == "org.amirite.jackdaw.perf"'`. Release builds compile
/// every call to nothing.
@MainActor
enum PerfLog {
    #if DEBUG
    static let enabled = ProcessInfo.processInfo.arguments.contains("-JackdawPerfLog")
    private static let log = Logger(subsystem: "org.amirite.jackdaw.perf", category: "perf")
    private static var marks: [String: ContinuousClock.Instant] = [:]
    private static var frames: FrameWatch?
    #endif

    /// Starts a stopwatch named `name`.
    static func mark(_ name: String) {
        #if DEBUG
        guard enabled else { return }
        marks[name] = .now
        #endif
    }

    /// Logs the time since `mark(name)` once, then forgets the mark.
    static func since(_ name: String, _ what: String) {
        #if DEBUG
        guard enabled, let start = marks.removeValue(forKey: name) else { return }
        log.notice("\(what, privacy: .public) \(ms(ContinuousClock.now - start), privacy: .public) ms")
        #endif
    }

    /// Logs a duration measured elsewhere (a decode on a background thread).
    nonisolated static func duration(_ what: String, _ duration: Duration) {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("-JackdawPerfLog") else { return }
        Logger(subsystem: "org.amirite.jackdaw.perf", category: "perf")
            .notice("\(what, privacy: .public) \(ms(duration), privacy: .public) ms")
        #endif
    }

    /// Starts counting dropped frames for `segment`.
    static func beginFrames(_ segment: String) {
        #if DEBUG
        guard enabled else { return }
        endFrames()
        frames = FrameWatch(segment)
        #endif
    }

    /// Logs the frames dropped since `beginFrames`.
    static func endFrames() {
        #if DEBUG
        guard enabled, let watch = frames else { return }
        frames = nil
        watch.stop()
        log.notice("\(watch.summary, privacy: .public)")
        #endif
    }

    nonisolated private static func ms(_ d: Duration) -> String {
        let c = d.components
        return String(format: "%.1f", Double(c.seconds) * 1000 + Double(c.attoseconds) / 1e15)
    }
}

#if DEBUG
/// Counts the gaps between display frames longer than 1.5 frames: time the main thread was
/// busy instead of drawing.
@MainActor
private final class FrameWatch: NSObject {
    let segment: String
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var started = CACurrentMediaTime()
    private var count = 0
    private var hitches = 0
    private var hitchTime: CFTimeInterval = 0
    private var longest: CFTimeInterval = 0

    init(_ segment: String) {
        self.segment = segment
        super.init()
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        defer { last = link.timestamp }
        count += 1
        guard last > 0 else { return }
        let expected = link.targetTimestamp - link.timestamp
        let gap = link.timestamp - last
        longest = max(longest, gap)
        if gap > expected * 1.5 {
            hitches += 1
            hitchTime += gap - expected
        }
    }

    func stop() { link?.invalidate(); link = nil }

    var summary: String {
        let seconds = max(CACurrentMediaTime() - started, 0.001)
        return String(format: "frames %@: %.1f s, %d frames, %d hitches, %.0f ms hitched (%.0f ms/s), longest gap %.0f ms",
                      segment, seconds, count, hitches, hitchTime * 1000, hitchTime * 1000 / seconds, longest * 1000)
    }
}
#endif
