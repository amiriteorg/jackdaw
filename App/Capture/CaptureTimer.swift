import AudioToolbox
import JackdawKit
import Observation
import SwiftUI
import UIKit

/// The self-timer and the intervalometer. Each photo is an ordinary capture, signed on its
/// own and filed like any other; what it signs about its series comes from `CaptureSeries`.
///
/// While a series runs the screen stays awake. It stops when the app leaves the screen
/// (the camera stops then too), and the next return says how far it got.
@MainActor @Observable
final class CaptureTimer {
    enum Mode: Hashable { case off, selfTimer3, selfTimer10, interval }

    /// What the next press of the shutter starts.
    var mode: Mode = .off
    /// The intervalometer's interval, in seconds, and its photo count (nil: until stopped).
    var interval = 5
    var count: Int? = 10

    /// The series under way, if any.
    private(set) var series: CaptureSeries?
    /// Seconds left before the self-timer's photo.
    private(set) var countdown: Int?
    /// Photos taken so far in the series under way.
    private(set) var taken = 0
    /// When the next photo of an interval series is due.
    private(set) var nextAt: Date?
    /// Said once on return when a series was stopped by the app leaving the screen.
    var stoppedNote: String?
    private var task: Task<Void, Never>?
    private var finished: (() -> Void)?

    var isRunning: Bool { series != nil }

    var plan: CaptureSeries.Plan? {
        switch mode {
        case .off: nil
        case .selfTimer3: .selfTimer(seconds: 3)
        case .selfTimer10: .selfTimer(seconds: 10)
        case .interval: .interval(seconds: interval, count: count)
        }
    }

    /// Starts the chosen timer. `shoot` takes a photo signed with the settings given; `quiet`
    /// says when nothing may be heard or said (discreet mode); `finished` hears the end.
    func start(quiet: @escaping () -> Bool, shoot: @escaping ([String: String]) -> Void, finished: @escaping () -> Void) {
        guard let plan, task == nil else { return }
        let series = CaptureSeries(plan: plan)
        self.series = series
        self.finished = finished
        taken = 0
        UIApplication.shared.isIdleTimerDisabled = true
        let clock = ContinuousClock()
        let start = clock.now
        task = Task { [weak self] in
            switch plan {
            case .selfTimer(let seconds):
                for left in stride(from: seconds, to: 0, by: -1) {
                    guard let self, !Task.isCancelled else { return }
                    self.countdown = left
                    if !quiet() { Self.tick(left, of: seconds) }
                    try? await clock.sleep(until: start + .seconds(seconds - left + 1))
                }
                guard let self, !Task.isCancelled else { return }
                self.countdown = nil
                shoot(series.settings(index: 1))
                self.taken = 1
            case .interval:
                var index = 1
                while let due = series.due(index) {
                    let at = start + .seconds(due)
                    guard let self, !Task.isCancelled else { return }
                    let wait = (at - clock.now).components
                    self.nextAt = Date().addingTimeInterval(Double(wait.seconds) + Double(wait.attoseconds) / 1e18)
                    try? await clock.sleep(until: at)
                    guard !Task.isCancelled else { return }
                    shoot(series.settings(index: index))
                    self.taken = index
                    index += 1
                }
            }
            self?.end()
        }
        if !quiet() { AccessibilityNotification.Announcement(Self.spokenStart(plan)).post() }
    }

    /// Stops the countdown or the series; photos already taken stay.
    func cancel() {
        guard task != nil else { return }
        task?.cancel()
        end()
    }

    private func end() {
        task = nil
        series = nil
        countdown = nil
        nextAt = nil
        UIApplication.shared.isIdleTimerDisabled = false
        let done = finished
        finished = nil
        done?()
    }

    /// A soft tick for each of the last three seconds, so someone in front of the camera
    /// knows when; it follows the ring/silent switch. Never in discreet mode.
    private static func tick(_ left: Int, of seconds: Int) {
        guard left <= 3 else { return }
        AudioServicesPlaySystemSound(1103)
        if left < seconds { AccessibilityNotification.Announcement("\(left)").post() }
    }

    private static func spokenStart(_ plan: CaptureSeries.Plan) -> String {
        switch plan {
        case .selfTimer(let seconds): "Self-timer, \(seconds) seconds"
        case .interval(let seconds, let count):
            "Taking a photo every \(CaptureSeries.spoken(seconds: seconds)), " + (count.map { "\($0) photos" } ?? "until stopped")
        }
    }

    /// The tag's short form: "3 S", "5 S × 10", "1 MIN × ∞".
    var shortLabel: String? {
        switch mode {
        case .off: nil
        case .selfTimer3: "3 S"
        case .selfTimer10: "10 S"
        case .interval: "\(CaptureSeries.label(seconds: interval).uppercased()) × \(count.map(String.init) ?? "∞")"
        }
    }
}

/// The HUD tag that chooses the timer: off, a 3 or 10 second self-timer, or the
/// series (a photo every so often) with its interval and photo count.
struct TimerTag: View {
    @Bindable var timer: CaptureTimer

    var body: some View {
        Menu {
            Picker("Timer", selection: $timer.mode) {
                Text("Off").tag(CaptureTimer.Mode.off)
                Text("Self-timer, 3 s").tag(CaptureTimer.Mode.selfTimer3)
                Text("Self-timer, 10 s").tag(CaptureTimer.Mode.selfTimer10)
                Text("Series").tag(CaptureTimer.Mode.interval)
            }
            if timer.mode == .interval {
                Picker("Every", selection: $timer.interval) {
                    ForEach(CaptureSeries.intervals, id: \.self) { Text(CaptureSeries.label(seconds: $0)).tag($0) }
                }
                .pickerStyle(.menu)
                Picker("Photos", selection: $timer.count) {
                    ForEach(CaptureSeries.counts, id: \.self) { Text("\($0)").tag(Optional($0)) }
                    Text("Until stopped").tag(Int?.none)
                }
                .pickerStyle(.menu)
                Text("Each photo is signed on its own, with its place in the series.")
            }
        } label: {
            Group {
                if let label = timer.shortLabel {
                    HUDTag(label, symbol: "timer", tone: .accent, trailing: "chevron.down")
                } else {
                    HUDTag("", symbol: "timer", tone: .plain, trailing: "chevron.down")
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .disabled(timer.isRunning)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Timer")
        .accessibilityValue(accessibilityValue)
        .accessibilityAddTraits(.isButton)
    }

    private var accessibilityValue: String {
        switch timer.mode {
        case .off: "Off"
        case .selfTimer3: "Self-timer, 3 seconds"
        case .selfTimer10: "Self-timer, 10 seconds"
        case .interval: "Every \(CaptureSeries.spoken(seconds: timer.interval)), " + (timer.count.map { "\($0) photos" } ?? "until stopped")
        }
    }
}

/// Over the viewfinder while a timer runs: the self-timer's countdown, or the series'
/// progress and the time to its next photo, with a way to stop either. Not in discreet mode.
struct TimerOverlay: View {
    let timer: CaptureTimer
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            if let left = timer.countdown {
                Theme.clockText("\(left)", size: 96)
                    .foregroundStyle(Theme.primary)
                    .frame(width: 150, height: 150)
                    .glass(Circle())
                    .contentTransition(.numericText(countsDown: true))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Self-timer")
                    .accessibilityValue("\(left) second\(left == 1 ? "" : "s") left")
                Button("Cancel", action: cancel)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.primary)
                    .frame(width: 140, height: 44)
                    .glass(Capsule(), interactive: true)
                    .accessibilityLabel("Cancel self-timer")
            } else if case .interval(let seconds, let count)? = timer.series?.plan {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(count.map { "\(timer.taken) of \($0)" } ?? "\(timer.taken) taken")
                            .font(Theme.mono(.subheadline, weight: .semibold))
                            .foregroundStyle(Theme.primary)
                        if let next = timer.nextAt {
                            TimelineView(.periodic(from: .now, by: 1)) { context in
                                Text("next in \(CaptureScreen.clock(max(0, next.timeIntervalSince(context.date).rounded(.up))))")
                                    .font(Theme.mono(.caption))
                                    .foregroundStyle(Theme.secondary)
                            }
                        }
                    }
                    Text("every \(CaptureSeries.label(seconds: seconds))")
                        .font(.caption)
                        .foregroundStyle(Theme.secondary)
                    Button("Stop", action: cancel)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.primary)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 44)
                        .glass(Capsule(), interactive: true)
                        .accessibilityLabel("Stop series")
                }
                .padding(.leading, 18)
                .padding(.trailing, 4)
                .padding(.vertical, 4)
                .glass(Capsule())
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Interval series")
            }
        }
    }
}

/// Stops a timer cleanly when it can't go on: the app leaves the screen (the camera stops
/// then) or the mode changes. Says on return how far a stopped series got.
struct CaptureTimerGuard: ViewModifier {
    let timer: CaptureTimer
    let mode: CaptureMode
    let scenePhase: ScenePhase
    let say: (String) -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: scenePhase) { _, phase in
                if phase == .background, timer.isRunning {
                    let taken = timer.taken
                    let series = timer.series
                    timer.cancel()
                    if case .interval? = series?.plan {
                        timer.stoppedNote = "Series stopped when Jackdaw left the screen · \(taken) photo\(taken == 1 ? "" : "s") taken"
                    }
                }
                if phase == .active, let note = timer.stoppedNote {
                    timer.stoppedNote = nil
                    say(note)
                }
            }
            .onChange(of: mode) { _, _ in timer.cancel() }
    }
}
