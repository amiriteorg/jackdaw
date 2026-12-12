import JackdawKit
import SwiftUI
import UIKit

/// The sound level meter: the live A-weighted level, Leq, Lmax, a graph of the last two
/// minutes, and the noise log with its clips. Listens while it is on screen, and while a log
/// runs, also with the screen locked.
struct NoiseMeterView: View {
    @Environment(AppModel.self) private var model
    @State private var savedBrightness: CGFloat?
    private var meter: NoiseMeter { NoiseMeter.shared }

    var body: some View {
        @Bindable var meter = NoiseMeter.shared
        ScrollView {
            VStack(spacing: 14) {
                levelCard
                graphCard
                logCard(meter)
                calibrationCard(meter)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Theme.ground)
        .navigationTitle("Sound level")
        .navigationBarTitleDisplayMode(.inline)
        .overlay { if meter.dark { NoiseDarkCover(since: meter.logStartedAt) { setDark(false) } } }
        .statusBarHidden(meter.dark)
        .persistentSystemOverlays(meter.dark ? .hidden : .automatic)
        .toolbar(meter.dark ? .hidden : .automatic, for: .navigationBar)
        .onAppear {
            meter.viewerAppeared(model)
            if meter.dark { dimScreen() }
        }
        .onDisappear {
            restoreBrightness()
            meter.viewerDisappeared()
        }
        .onChange(of: meter.isLogging) { _, logging in if !logging, meter.dark { setDark(false) } }
    }

    // MARK: Level

    private var levelCard: some View {
        Card {
            HStack {
                Eyebrow("Level")
                Spacer()
                Eyebrow("A-weighted, approximate")
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Theme.clockText(meter.level.map { String(format: "%.1f", $0) } ?? "––.–", size: 56)
                    .foregroundStyle(meter.isRunning && !meter.isInterrupted ? Theme.primary : Theme.tertiary)
                Text("dBA").font(.headline).foregroundStyle(Theme.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Level")
            .accessibilityValue(meter.level.map { String(format: "%.0f decibels A-weighted, approximate", $0) } ?? "No reading")
            Text("\(NoiseLog.approximateNote) Use the readings to compare and to document, not as a certified measurement.")
                .font(.footnote).foregroundStyle(Theme.secondary)
            if let problem = meter.problem {
                Text(problem).font(.footnote).foregroundStyle(Theme.attention)
            } else if meter.isInterrupted {
                Text("Paused: a call, another app or playback has the audio. Readings resume when it ends; the log shows the gap.")
                    .font(.footnote).foregroundStyle(Theme.attention)
            } else if !meter.isRunning {
                Text("Starting the microphone…").font(.footnote).foregroundStyle(Theme.secondary)
            }
            FactTable(rows: facts, monoValues: true)
            if !meter.isLogging, meter.isRunning {
                Button("Reset Leq and Lmax") { meter.resetStatistics() }
                    .buttonStyle(PillButtonStyle(prominent: false))
            }
        }
    }

    private var facts: [(String, String)] {
        var rows: [(String, String)] = [
            ("Leq", meter.leq.map { String(format: "%.1f dBA", $0) } ?? "–"),
            ("Lmax", meter.lmax.map { String(format: "%.1f dBA", $0) } ?? "–"),
            (meter.isLogging ? "Logged" : "Measured", CaptureScreen.clock(Double(meter.measuredSeconds)))
        ]
        if meter.isLogging {
            if meter.clipsEnabled { rows.append(("Clips saved", "\(meter.clipsSaved)")) }
            if !meter.markers.isEmpty { rows.append(("Marks", "\(meter.markers.count)")) }
        }
        if !meter.inputName.isEmpty { rows.append(("Input", meter.inputName)) }
        return rows
    }

    // MARK: Graph

    private var graphCard: some View {
        Card {
            HStack {
                Eyebrow("Last 2 minutes")
                Spacer()
                Eyebrow("Leq per second, Lmax")
            }
            LevelGraph(readings: meter.recent, threshold: meter.clipsEnabled ? meter.threshold : nil)
                .frame(height: 140)
        }
    }

    // MARK: Log

    private func logCard(_ meter: NoiseMeter) -> some View {
        @Bindable var meter = meter
        return Card {
            HStack {
                Eyebrow("Noise log")
                Spacer()
                if meter.isLogging, let start = meter.logStartedAt {
                    TimelineView(.periodic(from: start, by: 1)) { context in
                        HStack(spacing: 6) {
                            Circle().fill(Theme.live).frame(width: 7, height: 7)
                            Text(CaptureScreen.clock(context.date.timeIntervalSince(start))).font(Theme.mono(.footnote))
                                .foregroundStyle(Theme.primary)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Logging, \(CaptureScreen.spoken(context.date.timeIntervalSince(start)))")
                    }
                } else {
                    Eyebrow("signed when it ends")
                }
            }
            Text("Keeps one reading a second, also with the screen locked. Ending it saves the log as a signed capture: a chart with the readings inside it as CSV and JSON.")
                .font(.footnote).foregroundStyle(Theme.secondary)
            Toggle("Save a clip when it's loud", isOn: $meter.clipsEnabled)
                .disabled(meter.isLogging)
            if meter.clipsEnabled {
                Stepper(value: $meter.threshold, in: 30...110, step: 1) {
                    LabeledContent("Above", value: String(format: "%.0f dBA", meter.threshold))
                }
                .disabled(meter.isLogging)
                .accessibilityValue(String(format: "%.0f decibels A-weighted", meter.threshold))
                // Outside a list a menu picker shows no label of its own.
                LabeledContent("For") {
                    Picker("For", selection: $meter.holdSeconds) {
                        ForEach(NoiseMeter.holdChoices, id: \.self) { Text("\($0) s").tag($0) }
                    }
                    .labelsHidden()
                    .accessibilityLabel("Loud for")
                }
                .disabled(meter.isLogging)
                Text("A clip starts \(NoiseMeter.leadInSeconds) s before the loud stretch and ends after \(NoiseMeter.releaseSeconds) s below the threshold (at most \(NoiseMeter.maxClipSeconds / 60) min). It is signed like a dictaphone recording.")
                    .font(.footnote).foregroundStyle(Theme.secondary)
            }
            if meter.isLogging {
                if meter.clipActive {
                    Label("Saving a clip", systemImage: "circle.fill")
                        .font(.footnote.weight(.semibold)).foregroundStyle(Theme.live)
                        .labelStyle(.titleAndIcon)
                }
                Button { meter.stopLogging() } label: { Label("Stop and save log", systemImage: "stop.fill") }
                    .buttonStyle(PillButtonStyle())
                HStack(spacing: 8) {
                    Button { meter.mark() } label: { Label("Mark", systemImage: "flag") }
                        .buttonStyle(PillButtonStyle(prominent: false))
                        .accessibilityHint("Marks this moment in the log")
                    Button { setDark(true) } label: { Label("Dark", systemImage: "eye.slash") }
                        .buttonStyle(PillButtonStyle(prominent: false))
                        .accessibilityHint("Turns the screen black and hides the Live Activity; the log continues")
                }
            } else {
                Button { meter.startLogging() } label: { Label("Log noise", systemImage: "waveform.path.ecg") }
                    .buttonStyle(PillButtonStyle())
                    .disabled(!meter.isRunning)
            }
            if let notice = meter.notice, !meter.isLogging {
                Text(notice).font(.footnote).foregroundStyle(Theme.secondary)
            }
        }
    }

    // MARK: Calibration

    private func calibrationCard(_ meter: NoiseMeter) -> some View {
        @Bindable var meter = meter
        return Card {
            Eyebrow("Calibration")
            Stepper(value: $meter.calibrationOffset, in: -30...30, step: 0.5) {
                LabeledContent("Offset", value: String(format: "%+.1f dB", meter.calibrationOffset))
            }
            .disabled(meter.isLogging)
            .accessibilityValue(String(format: "%+.1f decibels", meter.calibrationOffset))
            Text("Hold the iPhone next to a calibrated sound level meter, and enter the difference between the two readings. Before the offset, a full-scale signal reads \(Int(SoundLevel.nominalFullScale)) dB. The offset is saved with every log.")
                .font(.footnote).foregroundStyle(Theme.secondary)
        }
    }

    // MARK: Dark

    private func setDark(_ on: Bool) {
        meter.setDark(on)
        if on { dimScreen() } else { restoreBrightness() }
    }

    private func dimScreen() {
        if savedBrightness == nil { savedBrightness = UIScreen.main.brightness }
        UIScreen.main.brightness = 0
    }

    private func restoreBrightness() {
        if let saved = savedBrightness {
            UIScreen.main.brightness = saved
            savedBrightness = nil
        }
    }
}

/// Leq per second (Frost) and Lmax (Steel) over the last two minutes, with the clip
/// threshold (amber) when clips are on.
private struct LevelGraph: View {
    let readings: [NoiseReading]
    let threshold: Double?

    var body: some View {
        let values = readings.flatMap { [$0.leq, $0.lmax] } + (threshold.map { [$0] } ?? [])
        let low = ((values.min() ?? 30) / 10).rounded(.down) * 10 - 10
        let high = max(low + 30, ((values.max() ?? 70) / 10).rounded(.up) * 10 + 10)
        let last = readings.last?.second ?? 0
        let span = CGFloat(NoiseMeter.graphSeconds)
        HStack(alignment: .top, spacing: 6) {
            VStack {
                Text("\(Int(high))")
                Spacer()
                Text("\(Int(low))")
            }
            .font(Theme.mono(.caption2)).foregroundStyle(Theme.secondary)
            .accessibilityHidden(true)
            Canvas { context, size in
                func point(_ second: Int, _ db: Double) -> CGPoint {
                    let x = size.width * (1 - CGFloat(last - second) / span)
                    let y = size.height * (1 - CGFloat((db - low) / (high - low)))
                    return CGPoint(x: x, y: min(size.height, max(0, y)))
                }
                for fraction in [0.0, 0.5, 1.0] {
                    var line = Path()
                    line.move(to: CGPoint(x: 0, y: size.height * fraction))
                    line.addLine(to: CGPoint(x: size.width, y: size.height * fraction))
                    context.stroke(line, with: .color(Theme.hairline), lineWidth: 1)
                }
                if let threshold {
                    var line = Path()
                    line.move(to: CGPoint(x: 0, y: point(last, threshold).y))
                    line.addLine(to: CGPoint(x: size.width, y: point(last, threshold).y))
                    context.stroke(line, with: .color(Theme.attention), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                }
                for (keyPath, color, width) in [(\NoiseReading.lmax, Theme.secondary, 1.0), (\NoiseReading.leq, Theme.primary, 1.8)] {
                    var path = Path()
                    var previous: Int?
                    for reading in readings {
                        let p = point(reading.second, reading[keyPath: keyPath])
                        // A gap (a call, playback) breaks the line rather than bridging it.
                        if let previous, reading.second == previous + 1 { path.addLine(to: p) } else { path.move(to: p) }
                        previous = reading.second
                    }
                    context.stroke(path, with: .color(color), lineWidth: width)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Graph of the last two minutes")
            .accessibilityValue(readings.isEmpty ? "No readings yet" : String(
                format: "Leq from %.0f to %.0f, highest Lmax %.0f decibels A-weighted",
                readings.map(\.leq).min() ?? 0, readings.map(\.leq).max() ?? 0, readings.map(\.lmax).max() ?? 0
            ))
        }
    }
}

/// Black screen while the log runs: nothing to see and no Live Activity. A double tap
/// brings the meter back. Mirrors the dictaphone's discreet mode.
private struct NoiseDarkCover: View {
    let since: Date?
    let onReveal: () -> Void

    var body: some View {
        Color.black
            .ignoresSafeArea()
            .overlay(alignment: .top) {
                HStack(spacing: 6) {
                    Circle().fill(Theme.live.opacity(0.5)).frame(width: 5, height: 5)
                    if let since {
                        TimelineView(.periodic(from: since, by: 1)) { context in
                            Text(CaptureScreen.clock(context.date.timeIntervalSince(since)))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.18))
                        }
                    }
                }
                .padding(.top, 8)
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2, perform: onReveal)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Screen dark, still logging")
            .accessibilityHint("Shows the meter")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, onReveal)
    }
}
