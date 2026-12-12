import Foundation
import Testing
@testable import JackdawKit

@Suite("Noise log: readings, CSV, JSON and the signed SVG")
struct NoiseLogTests {
    static let start = Date(timeIntervalSince1970: 1_797_000_000)  // 2026-12-11 14:40 UTC

    static func log(seconds: Int = 90) -> NoiseLog {
        let readings = (0..<seconds).map { second in
            NoiseLog.rounded(NoiseReading(second: second, leq: 45.04 + Double(second % 7), lmax: 52.96 + Double(second % 11)))
        }
        return NoiseLog(startedAt: start, endedAt: start.addingTimeInterval(Double(seconds)), timeZone: "Europe/London",
                        calibrationOffset: -2.5, sampleRate: 48_000, deviceModel: "iPhone17,1", systemVersion: "iOS 26.2",
                        appVersion: "1.6", input: "iPhone microphone", threshold: 55, holdSeconds: 5, readings: readings,
                        markers: [30], clips: [.init(start: 40, seconds: 12)])
    }

    @Test("Readings are kept to 0.1 dB")
    func rounding() {
        let reading = NoiseLog.rounded(NoiseReading(second: 3, leq: 45.04, lmax: 52.96))
        #expect(reading == NoiseReading(second: 3, leq: 45.0, lmax: 53.0))
    }

    @Test("The CSV has a header and one line per second with UTC times")
    func csv() {
        let lines = Self.log(seconds: 3).csv().split(separator: "\n")
        #expect(lines.count == 4)
        #expect(lines[0] == "second,time_utc,laeq_1s_db,lafmax_db")
        #expect(lines[1] == "0,2026-12-11T14:40:00Z,45.0,53.0")
        #expect(lines[3] == "2,2026-12-11T14:40:02Z,47.0,55.0")
    }

    @Test("Summary Leq and Lmax come from the readings")
    func summary() {
        let log = Self.log(seconds: 10)
        #expect(log.lmax == log.readings.map(\.lmax).max())
        #expect(abs(log.leq! - SoundLevel.leq(log.readings.map(\.leq))!) < 1e-9)
        #expect(NoiseLog(startedAt: Self.start, endedAt: Self.start, calibrationOffset: 0, sampleRate: 48_000,
                         deviceModel: "", systemVersion: "", appVersion: "", input: "").leq == nil)
    }

    @Test("The SVG carries the readings, the calibration, the device and the 'approximate' note, and reads back")
    func svg() throws {
        let log = Self.log()
        let svg = log.svg()
        #expect(svg.hasPrefix("<?xml"))
        #expect(svg.contains(NoiseLog.approximateNote))
        #expect(svg.contains("-2.5 dB"))
        #expect(svg.contains("iPhone17,1"))
        #expect(svg.contains("2026-12-11 14:40:00 +00:00"))  // London is on GMT in December
        #expect(svg.contains(log.csv()))
        #expect(!svg.contains("<script"))
        #expect(!svg.contains("href"))
        // Well-formed XML.
        let parser = XMLParser(data: Data(svg.utf8))
        #expect(parser.parse(), "\(parser.parserError.map { "\($0)" } ?? "")")
        let back = try #require(NoiseLog.extract(fromSVG: Data(svg.utf8)))
        #expect(back == log)
    }

    @Test("Text in the SVG is escaped")
    func escaping() {
        var log = Self.log(seconds: 2)
        log.input = "USB <mic> & \"co\""
        let svg = log.svg()
        #expect(svg.contains("USB &lt;mic&gt; &amp; &quot;co&quot;"))
        #expect(XMLParser(data: Data(svg.utf8)).parse())
    }

    @Test("Long logs are drawn with at most one point per pixel; the data keeps every second")
    func longLog() {
        let log = Self.log(seconds: 36_000)
        let buckets = NoiseLog.buckets(log.readings, count: 900)
        #expect(buckets.count <= 900)
        #expect(buckets.first?.second == 0)
        #expect(buckets.map(\.lmax).max() == log.lmax)
        #expect(log.csv().split(separator: "\n").count == 36_001)
    }

    @Test("An empty log still draws")
    func emptyLog() {
        let log = NoiseLog(startedAt: Self.start, endedAt: Self.start, calibrationOffset: 0, sampleRate: 48_000,
                           deviceModel: "T", systemVersion: "1", appVersion: "1", input: "")
        #expect(XMLParser(data: Data(log.svg().utf8)).parse())
        #expect(log.svg().contains("no readings"))
    }

    @Test("Signed through the capture path, the log is an intact, data-driven capture and keeps its library title")
    func signedLog() async throws {
        let dir = try Fixtures.tempDirectory()
        let store = try EvidenceStore(root: dir.appendingPathComponent("store"))
        let ingestor = EvidenceIngestor(store: store, signer: ProvenanceSigner(identity: try SigningIdentity.ephemeral(), timestampAuthority: nil))
        let log = Self.log()
        let raw = dir.appendingPathComponent("log.svg")
        try log.svg().write(to: raw, atomically: true, encoding: .utf8)
        var context = CaptureContext(capturedAt: log.startedAt, deviceModel: log.deviceModel, systemVersion: log.systemVersion,
                                     appVersion: log.appVersion, duration: log.duration,
                                     captureSettings: ["calibration_offset_db": "-2.5"])
        context.libraryTitle = "Noise log, 52 dBA"
        context.folder = "Flat 3"
        let item = try await ingestor.ingest(unsignedFile: raw, kind: .log, format: .svg, context: context)
        #expect(item.kind == .log)
        #expect(item.mimeType == "image/svg+xml")
        #expect(item.title == "Noise log, 52 dBA")
        #expect(item.sequence?.number == 1)
        let url = store.mediaURL(for: item)
        let report = try ProvenanceVerifier.verify(fileAt: url, mimeType: item.mimeType)
        #expect(report.isIntact)
        #expect(report.declaresCapture)
        #expect(report.signedCaptureSettings["calibration_offset_db"] == "-2.5")
        #expect(report.actions.first?.digitalSourceType?.hasSuffix("/dataDrivenMedia") == true)
        // The library title and folder are private: not in the signed manifest.
        #expect(!report.rawJSON.contains("52 dBA"))
        #expect(!report.rawJSON.contains("Flat 3"))
        // The readings are inside the signed file and read back from it.
        #expect(NoiseLog.extract(fromSVG: try Data(contentsOf: url)) == log)
    }

    @Test("Changing a reading in the signed log breaks the signature")
    func tamperedLog() async throws {
        let dir = try Fixtures.tempDirectory()
        let store = try EvidenceStore(root: dir.appendingPathComponent("store"))
        let ingestor = EvidenceIngestor(store: store, signer: ProvenanceSigner(identity: try SigningIdentity.ephemeral(), timestampAuthority: nil))
        let raw = dir.appendingPathComponent("log.svg")
        try Self.log(seconds: 5).svg().write(to: raw, atomically: true, encoding: .utf8)
        let item = try await ingestor.ingest(unsignedFile: raw, kind: .log, format: .svg,
                                             context: CaptureContext(capturedAt: Self.start, deviceModel: "T", systemVersion: "1", appVersion: "1"))
        let url = store.mediaURL(for: item)
        var text = try String(contentsOf: url, encoding: .utf8)
        let line = "0,2026-12-11T14:40:00Z,45.0,53.0"
        #expect(text.contains(line))
        text = text.replacingOccurrences(of: line, with: "0,2026-12-11T14:40:00Z,35.0,53.0")
        try text.write(to: url, atomically: true, encoding: .utf8)
        let report = try ProvenanceVerifier.verify(fileAt: url, mimeType: item.mimeType)
        #expect(!report.isIntact)
    }
}
