import JackdawKit
import SwiftUI

/// A saved noise log in the library: its chart and summary, read from the signed file
/// itself (the readings inside the SVG), not from any side record.
struct NoiseLogPreview: View {
    let url: URL
    @State private var log: NoiseLog?
    @State private var failed = false

    var body: some View {
        Card {
            HStack {
                Eyebrow("Noise log")
                Spacer()
                Eyebrow("A-weighted, approximate")
            }
            if let log {
                LogChart(log: log).frame(height: 160)
                FactTable(rows: Self.rows(log), monoValues: true)
                Text("\(NoiseLog.approximateNote) The signed file is a chart that opens in any browser, with every reading inside it as CSV and JSON.")
                    .font(.footnote).foregroundStyle(Theme.secondary)
            } else if failed {
                Text("The readings couldn't be read from this file.").font(.footnote).foregroundStyle(Theme.attention)
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .task(id: url) {
            let url = url
            log = await Task.detached(priority: .userInitiated) { Self.read(url) }.value
            failed = log == nil
        }
    }

    nonisolated static func read(_ url: URL) -> NoiseLog? {
        (try? Data(contentsOf: url)).flatMap(NoiseLog.extract(fromSVG:))
    }

    static func rows(_ log: NoiseLog) -> [(String, String)] {
        var rows: [(String, String)] = [
            ("Start", log.startedAt.formatted(date: .abbreviated, time: .standard)),
            ("Duration", CaptureScreen.clock(log.duration)),
            ("Leq", log.leq.map { String(format: "%.1f dBA", $0) } ?? "no readings"),
            ("Lmax", log.lmax.map { String(format: "%.1f dBA", $0) } ?? "no readings"),
            ("Calibration", String(format: "%+.1f dB", log.calibrationOffset))
        ]
        if let threshold = log.threshold {
            rows.append(("Clips", String(format: "%d at %.0f dBA for %d s", log.clips.count, threshold, log.holdSeconds ?? 0)))
        }
        if !log.markers.isEmpty { rows.append(("Marks", "\(log.markers.count)")) }
        return rows
    }

    /// For the file card: what the file is.
    nonisolated static func facts(_ url: URL) -> [(String, String)] {
        guard let log = read(url) else { return [("Format", "SVG document")] }
        return [
            ("Format", "SVG chart, readings as CSV and JSON inside"),
            ("Readings", "\(log.readings.count), one per second"),
            ("Weighting", "A; Lmax Fast (125 ms)"),
            ("Device", log.deviceModel),
            ("Input", log.input.isEmpty ? "–" : log.input)
        ]
    }
}

/// The whole log: Leq (Frost) and Lmax (Steel), clips shaded red (recorded), the threshold
/// amber and marks as ticks.
private struct LogChart: View {
    let log: NoiseLog

    var body: some View {
        let points = NoiseLog.buckets(log.readings, count: 300)
        let values = points.flatMap { [$0.leq, $0.lmax] } + (log.threshold.map { [$0] } ?? [])
        let low = ((values.min() ?? 30) / 10).rounded(.down) * 10 - 10
        let high = max(low + 30, ((values.max() ?? 70) / 10).rounded(.up) * 10 + 10)
        let total = max(1, Double(log.readings.last.map { $0.second + 1 } ?? 1))
        Canvas { context, size in
            func x(_ second: Double) -> CGFloat { size.width * CGFloat(second / total) }
            func y(_ db: Double) -> CGFloat { size.height * (1 - CGFloat((db - low) / (high - low))) }
            for clip in log.clips {
                let rect = CGRect(x: x(clip.start), y: 0, width: max(1, x(clip.start + clip.seconds) - x(clip.start)), height: size.height)
                context.fill(Path(rect), with: .color(Theme.live.opacity(0.18)))
            }
            for fraction in [0.0, 0.5, 1.0] {
                var line = Path()
                line.move(to: CGPoint(x: 0, y: size.height * fraction))
                line.addLine(to: CGPoint(x: size.width, y: size.height * fraction))
                context.stroke(line, with: .color(Theme.hairline), lineWidth: 1)
            }
            if let threshold = log.threshold {
                var line = Path()
                line.move(to: CGPoint(x: 0, y: y(threshold)))
                line.addLine(to: CGPoint(x: size.width, y: y(threshold)))
                context.stroke(line, with: .color(Theme.attention), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            }
            for mark in log.markers {
                var line = Path()
                line.move(to: CGPoint(x: x(mark), y: 0))
                line.addLine(to: CGPoint(x: x(mark), y: size.height))
                context.stroke(line, with: .color(Theme.secondary), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            }
            for (keyPath, color, width) in [(\NoiseReading.lmax, Theme.secondary, 1.0), (\NoiseReading.leq, Theme.primary, 1.6)] {
                var path = Path()
                for (index, point) in points.enumerated() {
                    let p = CGPoint(x: x(Double(point.second)), y: y(point[keyPath: keyPath]))
                    if index == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                context.stroke(path, with: .color(color), lineWidth: width)
            }
        }
        .overlay(alignment: .topLeading) {
            Text("\(Int(high)) dBA").font(Theme.mono(.caption2)).foregroundStyle(Theme.secondary).padding(2)
        }
        .overlay(alignment: .bottomLeading) {
            Text("\(Int(low))").font(Theme.mono(.caption2)).foregroundStyle(Theme.secondary).padding(2)
        }
        .accessibilityElement()
        .accessibilityLabel("Chart of the noise log")
        .accessibilityValue(String(format: "Leq %.0f, highest Lmax %.0f decibels A-weighted, over %@; %d clips",
                                   log.leq ?? 0, log.lmax ?? 0, CaptureScreen.spoken(log.duration), log.clips.count))
    }
}
