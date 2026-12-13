import Foundation

/// A noise log's readings, read back from the signed SVG for an interactive chart: from its
/// JSON block when it is there (every detail), else from its CSV block (the readings alone).
/// Nothing is recomputed from audio; the chart says it was read from the file.
public struct NoiseLogChartData: Sendable {
    public enum Source: String, Sendable {
        case json = "JSON"
        case csv = "CSV"
    }

    /// The whole log, when the JSON block could be read.
    public var log: NoiseLog?
    public var readings: [NoiseReading]
    public var source: Source

    /// Reads the embedded data of an SVG this app wrote; nil for anything else.
    public static func read(svg data: Data) -> NoiseLogChartData? {
        if let log = NoiseLog.extract(fromSVG: data) {
            return NoiseLogChartData(log: log, readings: log.readings, source: .json)
        }
        let text = String(decoding: data, as: UTF8.self)
        guard let open = text.range(of: "<jackdaw:csv id=\"\(NoiseLog.csvElementID)\"><![CDATA["),
              let close = text.range(of: "]]></jackdaw:csv>", range: open.upperBound..<text.endIndex) else { return nil }
        let readings = readings(csv: String(text[open.upperBound..<close.lowerBound]))
        guard !readings.isEmpty else { return nil }
        return NoiseLogChartData(log: nil, readings: readings, source: .csv)
    }

    /// Rows of `second,time_utc,laeq_1s_db,lafmax_db`; the header and any row that doesn't
    /// parse are skipped.
    public static func readings(csv: String) -> [NoiseReading] {
        csv.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count >= 4, let second = Int(fields[0].trimmingCharacters(in: .whitespaces)),
                  let leq = Double(fields[2].trimmingCharacters(in: .whitespaces)),
                  let lmax = Double(fields[3].trimmingCharacters(in: .whitespaces)),
                  leq.isFinite, lmax.isFinite else { return nil }
            return NoiseReading(second: second, leq: leq, lmax: lmax)
        }
    }

    /// At most `count` points to draw (Leq energy-averaged, Lmax the highest in each bucket).
    public func points(count: Int) -> [NoiseReading] { NoiseLog.buckets(readings, count: count) }

    /// The reading for the second nearest to `second`, for the chart's selection.
    public func reading(nearest second: Double) -> NoiseReading? {
        guard !readings.isEmpty, second.isFinite else { return nil }
        // Readings are in order of time; find the first at or after, then compare with the one before.
        var low = 0, high = readings.count
        while low < high {
            let mid = (low + high) / 2
            if Double(readings[mid].second) < second { low = mid + 1 } else { high = mid }
        }
        if low == readings.count { return readings.last }
        if low == 0 { return readings.first }
        let before = readings[low - 1], after = readings[low]
        return second - Double(before.second) <= Double(after.second) - second ? before : after
    }

    /// The y range to draw: whole tens around the readings and the clip threshold, at least 30 dB.
    public func levelRange() -> ClosedRange<Double> {
        let values = readings.flatMap { [$0.leq, $0.lmax] } + (log?.threshold.map { [$0] } ?? [])
        let low = ((values.min() ?? 30) / 10).rounded(.down) * 10 - 10
        let high = max(low + 30, ((values.max() ?? 70) / 10).rounded(.up) * 10 + 10)
        return low...high
    }
}
