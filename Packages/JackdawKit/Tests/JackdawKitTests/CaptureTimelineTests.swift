import Foundation
import Testing
@testable import JackdawCore

@Suite("Capture timeline")
struct CaptureTimelineTests {
    /// A fixed calendar, so day boundaries don't follow the machine running the tests.
    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return c
    }()

    /// `day` March 2026, `hour`:`minute`:`second` in Berlin.
    static func at(_ hour: Int, _ minute: Int, _ second: Int = 0, day: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour, minute: minute, second: second))!
    }

    static func point(_ date: Date, _ duration: TimeInterval? = nil) -> CaptureTimeline.Point {
        CaptureTimeline.Point(id: UUID(), date: date, duration: duration)
    }

    static func item(at date: Date, kind: EvidenceItem.Kind = .photo, folder: String? = nil, timestamped: Bool = false,
                     signedAt: Date? = nil, copy: Bool = false) -> EvidenceItem {
        EvidenceItem(
            id: UUID(), kind: kind, createdAt: date, fileName: "f", mimeType: "image/jpeg", sha256: "ab", byteCount: 1,
            signature: SignatureRecord(signedAt: signedAt ?? date, timestamped: timestamped, timestampAuthority: nil,
                                       signerFingerprint: "ff", manifestLabel: nil),
            title: "t", derivedFrom: copy ? DerivedSource(sourceID: UUID(), sourceSHA256: "cd", edit: "e") : nil, folder: folder
        )
    }

    @Test("Captures are grouped by local day, oldest first")
    func days() {
        let late = Self.point(Self.at(23, 50))
        let early = Self.point(Self.at(8, 0))
        let next = Self.point(Self.at(0, 10, day: 13))
        let days = CaptureTimeline.days([next, late, early], calendar: Self.calendar)
        #expect(days.count == 2)
        #expect(days[0].start == Self.at(0, 0))
        #expect(days[0].points == [early, late])
        #expect(days[1].points == [next])
    }

    @Test("A gap runs from the end of a recording to the next capture; overlaps leave none")
    func gaps() {
        let recording = Self.point(Self.at(10, 0), 600)          // 10:00–10:10
        let during = Self.point(Self.at(10, 5))                    // inside the recording
        let after = Self.point(Self.at(10, 40))                    // 30 min after it ended
        let soon = Self.point(Self.at(10, 41))
        let gaps = CaptureTimeline.gaps([after, during, recording, soon], atLeast: 15 * 60)
        #expect(gaps == [CaptureTimeline.Gap(from: Self.at(10, 10), to: Self.at(10, 40))])
        #expect(gaps[0].length == 30 * 60)
        #expect(CaptureTimeline.gaps([recording, during], atLeast: 1).isEmpty)
    }

    @Test("Long stretches are folded into gap rows; days get headers and the night is a gap")
    func layoutFolds() {
        let points = [Self.point(Self.at(9, 0)), Self.point(Self.at(9, 1)), Self.point(Self.at(14, 0)),
                      Self.point(Self.at(9, 30, day: 13))]
        // 0.1 pt/s: folding above 96 pt folds stretches longer than 16 minutes.
        let rows = CaptureTimeline.layout(points, scale: 0.1, calendar: Self.calendar)
        guard rows.count == 7 else { Issue.record("rows: \(rows)"); return }
        #expect(rows[0] == .day(start: Self.at(0, 0), count: 3))
        guard case .span(let morning) = rows[1] else { Issue.record("not a span"); return }
        #expect(morning.marks.count == 2)
        #expect(rows[2] == .gap(.init(from: Self.at(9, 1), to: Self.at(14, 0))))
        guard case .span = rows[3] else { Issue.record("not a span"); return }
        #expect(rows[4] == .gap(.init(from: Self.at(14, 0), to: Self.at(9, 30, day: 13))))
        #expect(rows[5] == .day(start: Self.at(0, 0, day: 13), count: 1))
        guard case .span = rows[6] else { Issue.record("not a span"); return }
    }

    @Test("Zoomed in, nothing folds within the day and positions follow the clock")
    func layoutAtScale() {
        let a = Self.point(Self.at(9, 0)), b = Self.point(Self.at(9, 10)), c = Self.point(Self.at(9, 20), 120)
        let rows = CaptureTimeline.layout([a, b, c], scale: 1, calendar: Self.calendar, rowHeight: 56, foldAbove: 2000)
        #expect(rows.count == 2)
        guard case .span(let span) = rows[1] else { Issue.record("not a span"); return }
        #expect(span.marks.map(\.y) == [0, 600, 1200])
        #expect(span.marks.map(\.labelY) == [0, 600, 1200])
        #expect(span.marks[2].extent == 120)
        #expect(span.end == Self.at(9, 22))
        #expect(span.height == 1320)
        // 1 pt/s with 44 pt spacing: a tick each minute, on the minute.
        #expect(span.ticks.first?.date == Self.at(9, 0))
        #expect(span.ticks.count == 23)
    }

    @Test("Rows of captures close together are pushed down so they don't overlap")
    func labelsDoNotOverlap() {
        let points = (0..<4).map { Self.point(Self.at(9, 0, $0 * 5)) }
        let rows = CaptureTimeline.layout(points, scale: 0.5, calendar: Self.calendar, rowHeight: 56)
        guard case .span(let span) = rows[1] else { Issue.record("not a span"); return }
        #expect(span.marks.map(\.y) == [0, 2.5, 5, 7.5])
        #expect(span.marks.map(\.labelY) == [0, 56, 112, 168])
        #expect(span.height == 224)
    }

    @Test("Tick steps widen as the axis zooms out, and stop when even half a day would crowd")
    func tickSteps() {
        #expect(CaptureTimeline.tickStep(scale: 1, spacing: 44) == 60)
        #expect(CaptureTimeline.tickStep(scale: 0.05, spacing: 44) == 900)
        #expect(CaptureTimeline.tickStep(scale: 0.0001, spacing: 44) == nil)
    }

    @Test("Ticks sit on whole local hours in a half-hour time zone")
    func ticksFollowLocalTime() {
        var india = Calendar(identifier: .gregorian)
        india.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        let start = india.date(from: DateComponents(year: 2026, month: 3, day: 12, hour: 9, minute: 20))!
        let ticks = CaptureTimeline.ticks(from: start, through: start.addingTimeInterval(3 * 3600), scale: 0.02,
                                          spacing: 44, calendar: india)
        #expect(!ticks.isEmpty)
        for tick in ticks {
            let parts = india.dateComponents([.minute, .second], from: tick.date)
            #expect(parts.minute == 0 && parts.second == 0)
        }
    }

    @Test("The fitting scale shows the whole case, within the zoom limits")
    func fittingScale() {
        let day = [Self.point(Self.at(9, 0)), Self.point(Self.at(17, 0))]
        #expect(abs(CaptureTimeline.fittingScale(day, height: 800) - 800.0 / (8 * 3600)) < 1e-12)
        #expect(CaptureTimeline.fittingScale([Self.point(Self.at(9, 0))], height: 800) == CaptureTimeline.closestScale)
        let year = [Self.point(Self.at(9, 0, day: 1)), Self.point(Self.at(9, 0, day: 1).addingTimeInterval(365 * 86400))]
        #expect(CaptureTimeline.fittingScale(year, height: 800) == CaptureTimeline.farthestScale)
    }

    @Test("The clock source says what the time rests on")
    func clockSource() {
        let now = Self.at(9, 0)
        #expect(ClockSource(Self.item(at: now)) == .phoneClock)
        #expect(ClockSource(Self.item(at: now)).label == "Phone clock only")
        let stamped = ClockSource(Self.item(at: now, timestamped: true, signedAt: now.addingTimeInterval(2)))
        #expect(stamped == .trustedTimestamp(signedAfter: 2))
        #expect(stamped.label == "Trusted timestamp")
        let later = ClockSource(Self.item(at: now, timestamped: true, signedAt: now.addingTimeInterval(3 * 3600 + 600)))
        #expect(later.label == "Trusted timestamp, 3 h 10 min later")
        #expect(ClockSource(Self.item(at: now, timestamped: true, copy: true)) == .copyMade)
    }

    @Test("The filter picks a folder and a kind, and leaves copies out unless asked")
    func filter() {
        let photo = Self.item(at: Self.at(9, 0), folder: "Flat 3")
        let audio = Self.item(at: Self.at(9, 0), kind: .audio, folder: "Flat 3")
        let elsewhere = Self.item(at: Self.at(9, 0))
        let copy = Self.item(at: Self.at(9, 0), folder: "Flat 3", copy: true)
        let items = [photo, audio, elsewhere, copy]
        #expect(items.filter(TimelineFilter().includes) == [photo, audio, elsewhere])
        #expect(items.filter(TimelineFilter(folder: "Flat 3").includes) == [photo, audio])
        #expect(items.filter(TimelineFilter(folder: "Flat 3", kind: .audio).includes) == [audio])
        #expect(items.filter(TimelineFilter(folder: "Flat 3", includeCopies: true).includes) == [photo, audio, copy])
    }

    @Test("Lengths read in plain words")
    func durations() {
        #expect(CaptureTimeline.duration(45) == "45 s")
        #expect(CaptureTimeline.duration(125) == "2 min 5 s")
        #expect(CaptureTimeline.duration(1500) == "25 min")
        #expect(CaptureTimeline.duration(4 * 3600 + 12 * 60) == "4 h 12 min")
        #expect(CaptureTimeline.duration(86400) == "1 day")
        #expect(CaptureTimeline.duration(3 * 86400 + 7200) == "3 days 2 h")
    }
}
