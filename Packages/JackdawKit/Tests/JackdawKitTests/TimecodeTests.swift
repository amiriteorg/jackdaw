import Foundation
import Testing
@testable import JackdawCore

@Suite("Timecode")
struct TimecodeTests {
    let utc = TimeZone(identifier: "UTC")!

    @Test("Time of day to the frame, at each recording rate")
    func frames() {
        // 2026-12-12 14:03:22 UTC, plus 0.6 s.
        let date = Date(timeIntervalSince1970: 1_797_084_202.6)
        #expect(Timecode(timeOfDay: date, rate: 30, timeZone: utc).description == "14:03:22:18")
        #expect(Timecode(timeOfDay: date, rate: 25, timeZone: utc).description == "14:03:22:15")
        #expect(Timecode(timeOfDay: date, rate: 24, timeZone: utc).description == "14:03:22:14")
        #expect(Timecode(timeOfDay: date, rate: 30, timeZone: utc).spoken == "14:03:22")
        // The local time of day, not UTC.
        let berlin = TimeZone(identifier: "Europe/Berlin")!
        #expect(Timecode(timeOfDay: date, rate: 30, timeZone: berlin).description == "15:03:22:18")
    }

    @Test("Frames stay within the second: never the rate itself, never negative")
    func bounds() {
        let justBefore = Date(timeIntervalSince1970: 1_797_084_202.99999)
        #expect(Timecode(timeOfDay: justBefore, rate: 30, timeZone: utc).frames == 29)
        let onTheSecond = Date(timeIntervalSince1970: 1_797_084_202)
        #expect(Timecode(timeOfDay: onTheSecond, rate: 30, timeZone: utc).frames == 0)
        let beforeReference = Date(timeIntervalSinceReferenceDate: -0.25)
        #expect(Timecode(timeOfDay: beforeReference, rate: 24, timeZone: utc).description == "23:59:59:18")
        #expect(Timecode(timeOfDay: onTheSecond, rate: 0, timeZone: utc).rate == 1)
    }

    @Test("The start timecode is signed with the clock it came from")
    func startSettings() {
        let date = Date(timeIntervalSince1970: 1_797_084_202.6)
        let zone = TimeZone(secondsFromGMT: -(3 * 3600 + 1800))!
        let settings = Timecode.startSettings(at: date, rate: 25, timeZone: zone, fromFirstFrame: true)
        #expect(settings["start_timecode"] == "10:33:22:15 (25 fps, non-drop frame)")
        #expect(settings["timecode_clock"]?.contains("UTC-03:30") == true)
        #expect(settings["timecode_clock"]?.contains("not checked against a time reference") == true)
        #expect(settings["timecode_clock"]?.hasSuffix("first frame's capture time") == true)
        let fallback = Timecode.startSettings(at: date, rate: 25, timeZone: zone, fromFirstFrame: false)
        #expect(fallback["timecode_clock"]?.contains("first frame's time unavailable") == true)
    }
}
