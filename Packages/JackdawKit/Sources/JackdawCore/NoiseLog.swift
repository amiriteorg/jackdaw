import Foundation

/// A session of the sound level meter: one reading per second, with what is needed to read
/// them (start time, calibration, reference, device).
///
/// It is saved as an SVG document: a chart a person can open in any browser, with the
/// readings inside it as CSV and JSON, and Content Credentials embedded in the file.
/// (C2PA can sign SVG; it can't sign a bare CSV or JSON file.)
public struct NoiseLog: Codable, Hashable, Sendable {
    public static let formatVersion = 1
    public static let approximateNote = "Approximate: phone microphones aren't calibrated."
    /// Ids of the data blocks inside the SVG, for anyone extracting them.
    public static let csvElementID = "jackdaw-noise-log-csv"
    public static let jsonElementID = "jackdaw-noise-log-json"
    /// The XML namespace of those blocks: a name only, never fetched.
    public static let namespace = "urn:jackdaw:noise-log:1"

    /// A clip saved during the log, in seconds from its start.
    public struct Clip: Codable, Hashable, Sendable {
        public var start: Double
        public var seconds: Double
        public init(start: Double, seconds: Double) {
            self.start = start
            self.seconds = seconds
        }
    }

    public var format = NoiseLog.formatVersion
    public var startedAt: Date
    public var endedAt: Date
    /// The time zone the log was made in, for the chart's clock times.
    public var timeZone: String
    public var calibrationOffset: Double
    public var nominalFullScale = SoundLevel.nominalFullScale
    public var weighting = "A-weighted (IEC 61672-1); Leq per second; Lmax Fast (125 ms)"
    public var sampleRate: Double
    public var deviceModel: String
    public var systemVersion: String
    public var appVersion: String
    public var input: String
    /// The clip threshold and how long the level had to stay above it; nil when clips were off.
    public var threshold: Double?
    public var holdSeconds: Int?
    public var readings: [NoiseReading]
    /// Seconds from the start where the person marked a moment.
    public var markers: [Double]
    public var clips: [Clip]
    public var note = NoiseLog.approximateNote

    public init(startedAt: Date, endedAt: Date, timeZone: String = TimeZone.current.identifier, calibrationOffset: Double,
                sampleRate: Double, deviceModel: String, systemVersion: String, appVersion: String, input: String,
                threshold: Double? = nil, holdSeconds: Int? = nil, readings: [NoiseReading] = [],
                markers: [Double] = [], clips: [Clip] = []) {
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.timeZone = timeZone
        self.calibrationOffset = calibrationOffset
        self.sampleRate = sampleRate
        self.deviceModel = deviceModel
        self.systemVersion = systemVersion
        self.appVersion = appVersion
        self.input = input
        self.threshold = threshold
        self.holdSeconds = holdSeconds
        self.readings = readings
        self.markers = markers
        self.clips = clips
    }

    /// Readings are kept to 0.1 dB: finer digits would claim a precision the microphone lacks.
    public static func rounded(_ reading: NoiseReading) -> NoiseReading {
        NoiseReading(second: reading.second, leq: (reading.leq * 10).rounded() / 10, lmax: (reading.lmax * 10).rounded() / 10)
    }

    /// The equivalent level over the whole log.
    public var leq: Double? { SoundLevel.leq(readings.map(\.leq)) }
    /// The highest Fast level in the log.
    public var lmax: Double? { SoundLevel.lmax(readings.map(\.lmax)) }
    public var duration: TimeInterval { endedAt.timeIntervalSince(startedAt) }

    // MARK: CSV and JSON

    public func csv() -> String {
        var lines = ["second,time_utc,laeq_1s_db,lafmax_db"]
        lines.reserveCapacity(readings.count + 1)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        for reading in readings {
            let time = iso.string(from: startedAt.addingTimeInterval(Double(reading.second)))
            lines.append("\(reading.second),\(time),\(Self.decimal(reading.leq)),\(Self.decimal(reading.lmax))")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    static func decimal(_ value: Double) -> String { String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), value) }

    // MARK: SVG

    /// The log as a self-contained SVG: a summary, a chart of Leq and Lmax per second with
    /// the threshold, clips and marks, and the readings as CSV and JSON in metadata blocks.
    /// No scripts, fonts or links to anything outside the file.
    public func svg() -> String {
        let width = 1000.0, height = 620.0
        let chart = (x: 70.0, y: 230.0, w: 900.0, h: 330.0)
        let zone = TimeZone(identifier: timeZone) ?? .gmt
        let total = max(1.0, Double(readings.last.map { $0.second + 1 } ?? 1))

        let values = readings.flatMap { [$0.leq, $0.lmax] } + (threshold.map { [$0] } ?? [])
        let low = ((values.min() ?? 30) - 5) / 10
        let high = ((values.max() ?? 80) + 5) / 10
        let yMin = low.rounded(.down) * 10, yMax = max(low.rounded(.down) * 10 + 20, high.rounded(.up) * 10)
        func x(_ second: Double) -> Double { chart.x + chart.w * second / total }
        func y(_ db: Double) -> Double { chart.y + chart.h * (1 - (db - yMin) / (yMax - yMin)) }
        func f(_ v: Double) -> String { String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), v) }

        var out: [String] = []
        out.append(#"<?xml version="1.0" encoding="UTF-8"?>"#)
        out.append(#"<svg xmlns="http://www.w3.org/2000/svg" xmlns:jackdaw="\#(Self.namespace)" width="\#(Int(width))" height="\#(Int(height))" viewBox="0 0 \#(Int(width)) \#(Int(height))" font-family="-apple-system, Helvetica, Arial, sans-serif">"#)
        out.append("<title>Noise log \(Self.escape(Self.stamp(startedAt, zone)))</title>")
        out.append("<desc>\(Self.escape(Self.approximateNote)) Sound levels recorded by Jackdaw on \(Self.escape(deviceModel)); one reading per second. The readings are in the metadata, as CSV (\(Self.csvElementID)) and JSON (\(Self.jsonElementID)).</desc>")
        // One metadata element: c2pa-rs refuses an SVG with more than one, where it keeps
        // its manifest.
        out.append("<metadata>")
        out.append("<jackdaw:csv id=\"\(Self.csvElementID)\"><![CDATA[\n\(csv())]]></jackdaw:csv>")
        if let json = try? jsonData() {
            out.append("<jackdaw:json id=\"\(Self.jsonElementID)\"><![CDATA[\(String(decoding: json, as: UTF8.self))]]></jackdaw:json>")
        }
        out.append("</metadata>")
        out.append(##"<rect width="100%" height="100%" fill="#FFFFFF"/>"##)

        // Summary.
        let hms = Self.duration(duration)
        let summary: [(String, String)] = [
            ("Start", Self.stamp(startedAt, zone)),
            ("End", Self.stamp(endedAt, zone)),
            ("Duration", hms),
            ("Leq", leq.map { "\(f($0)) dBA" } ?? "no readings"),
            ("Lmax", lmax.map { "\(f($0)) dBA" } ?? "no readings"),
            ("Calibration offset", "\(calibrationOffset >= 0 ? "+" : "")\(f(calibrationOffset)) dB (full scale read as \(f(nominalFullScale)) dB before it)"),
            ("Clips", threshold.map { "at \(f($0)) dBA held for \(holdSeconds ?? 0) s: \(clips.count) saved" } ?? "off"),
            ("Device", "\(deviceModel), \(systemVersion), Jackdaw \(appVersion)\(input.isEmpty ? "" : ", \(input)")")
        ]
        out.append(##"<text x="70" y="48" font-size="24" font-weight="600" fill="#0B0D10">Noise log</text>"##)
        out.append("<text x=\"70\" y=\"74\" font-size=\"14\" fill=\"#8A4B00\">\(Self.escape(Self.approximateNote)) \(Self.escape(weighting)).</text>")
        for (index, row) in summary.enumerated() {
            let column = Double(index / 4), line = Double(index % 4)
            let left = 70 + column * 450, top = 108 + line * 26
            out.append("<text x=\"\(f(left))\" y=\"\(f(top))\" font-size=\"14\" fill=\"#4A5260\">\(Self.escape(row.0))</text>")
            out.append("<text x=\"\(f(left + 140))\" y=\"\(f(top))\" font-size=\"14\" fill=\"#0B0D10\">\(Self.escape(row.1))</text>")
        }

        // Grid and axes.
        var db = yMin
        while db <= yMax + 0.01 {
            out.append("<line x1=\"\(f(chart.x))\" y1=\"\(f(y(db)))\" x2=\"\(f(chart.x + chart.w))\" y2=\"\(f(y(db)))\" stroke=\"#E3E6EA\" stroke-width=\"1\"/>")
            out.append("<text x=\"\(f(chart.x - 8))\" y=\"\(f(y(db) + 4))\" font-size=\"12\" text-anchor=\"end\" fill=\"#4A5260\">\(Int(db))</text>")
            db += 10
        }
        out.append("<text x=\"\(f(chart.x - 8))\" y=\"\(f(chart.y - 12))\" font-size=\"12\" text-anchor=\"end\" fill=\"#4A5260\">dBA</text>")
        for tick in 0...4 {
            let second = total * Double(tick) / 4
            let label = Self.clock(startedAt.addingTimeInterval(second), zone)
            let anchor = tick == 0 ? "start" : tick == 4 ? "end" : "middle"
            out.append("<text x=\"\(f(x(second)))\" y=\"\(f(chart.y + chart.h + 20))\" font-size=\"12\" text-anchor=\"\(anchor)\" fill=\"#4A5260\">\(label)</text>")
        }

        // Clips (red: recorded), threshold (amber: attention), marks.
        for clip in clips {
            let left = x(clip.start), right = x(min(total, clip.start + clip.seconds))
            out.append("<rect x=\"\(f(left))\" y=\"\(f(chart.y))\" width=\"\(f(max(1, right - left)))\" height=\"\(f(chart.h))\" fill=\"#FF453A\" fill-opacity=\"0.12\"/>")
        }
        if let threshold {
            out.append("<line x1=\"\(f(chart.x))\" y1=\"\(f(y(threshold)))\" x2=\"\(f(chart.x + chart.w))\" y2=\"\(f(y(threshold)))\" stroke=\"#C77800\" stroke-width=\"1.5\" stroke-dasharray=\"6 4\"/>")
        }
        for mark in markers {
            out.append("<line x1=\"\(f(x(mark)))\" y1=\"\(f(chart.y))\" x2=\"\(f(x(mark)))\" y2=\"\(f(chart.y + chart.h))\" stroke=\"#0B0D10\" stroke-width=\"1\" stroke-dasharray=\"2 3\"/>")
        }

        // Series, at most one point per chart pixel: Leq energy-averaged, Lmax the highest.
        let buckets = Self.buckets(readings, count: Int(chart.w))
        let lmaxPoints = buckets.map { "\(f(x(Double($0.second)))),\(f(y($0.lmax)))" }.joined(separator: " ")
        let leqPoints = buckets.map { "\(f(x(Double($0.second)))),\(f(y($0.leq)))" }.joined(separator: " ")
        if !buckets.isEmpty {
            out.append("<polyline points=\"\(lmaxPoints)\" fill=\"none\" stroke=\"#A3AAB4\" stroke-width=\"1\"/>")
            out.append("<polyline points=\"\(leqPoints)\" fill=\"none\" stroke=\"#0B0D10\" stroke-width=\"1.5\"/>")
        }
        out.append("<rect x=\"\(f(chart.x))\" y=\"\(f(chart.y))\" width=\"\(f(chart.w))\" height=\"\(f(chart.h))\" fill=\"none\" stroke=\"#A3AAB4\" stroke-width=\"1\"/>")

        // Key.
        let keyY = height - 22
        out.append("<line x1=\"70\" y1=\"\(f(keyY - 4))\" x2=\"94\" y2=\"\(f(keyY - 4))\" stroke=\"#0B0D10\" stroke-width=\"1.5\"/>")
        out.append("<text x=\"100\" y=\"\(f(keyY))\" font-size=\"12\" fill=\"#4A5260\">Leq per second</text>")
        out.append("<line x1=\"210\" y1=\"\(f(keyY - 4))\" x2=\"234\" y2=\"\(f(keyY - 4))\" stroke=\"#A3AAB4\" stroke-width=\"1\"/>")
        out.append("<text x=\"240\" y=\"\(f(keyY))\" font-size=\"12\" fill=\"#4A5260\">Lmax (Fast)</text>")
        if threshold != nil {
            out.append("<line x1=\"330\" y1=\"\(f(keyY - 4))\" x2=\"354\" y2=\"\(f(keyY - 4))\" stroke=\"#C77800\" stroke-width=\"1.5\" stroke-dasharray=\"6 4\"/>")
            out.append("<text x=\"360\" y=\"\(f(keyY))\" font-size=\"12\" fill=\"#4A5260\">Clip threshold; shaded: clip saved</text>")
        }
        out.append("</svg>")
        return out.joined(separator: "\n") + "\n"
    }

    /// Readings reduced to at most `count` points for drawing: Leq energy-averaged and Lmax
    /// the highest in each bucket, placed at the bucket's first second.
    public static func buckets(_ readings: [NoiseReading], count: Int) -> [NoiseReading] {
        guard readings.count > count, count > 0 else { return readings }
        let size = Int((Double(readings.count) / Double(count)).rounded(.up))
        return stride(from: 0, to: readings.count, by: size).map { start in
            let slice = readings[start..<min(readings.count, start + size)]
            return NoiseReading(second: slice.first!.second,
                                leq: SoundLevel.leq(slice.map(\.leq)) ?? 0,
                                lmax: SoundLevel.lmax(slice.map(\.lmax)) ?? 0)
        }
    }

    // MARK: Reading the log back

    /// The log carried in an SVG this app wrote, read from its JSON block. Nil for anything else.
    public static func extract(fromSVG data: Data) -> NoiseLog? {
        let text = String(decoding: data, as: UTF8.self)
        guard let open = text.range(of: "<jackdaw:json id=\"\(jsonElementID)\"><![CDATA["),
              let close = text.range(of: "]]></jackdaw:json>", range: open.upperBound..<text.endIndex) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(NoiseLog.self, from: Data(text[open.upperBound..<close.lowerBound].utf8))
    }

    // MARK: Text

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// "2026-12-12 22:04:05 +01:00": a reader elsewhere sees the offset, not just a clock time.
    static func stamp(_ date: Date, _ zone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss xxx"
        return formatter.string(from: date)
    }

    static func clock(_ date: Date, _ zone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }
}
