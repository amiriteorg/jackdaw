import Foundation
import Testing
@testable import JackdawKit

@Suite("Readout above the shutter")
struct CaptureReadoutTests {
    let raw = CaptureReadout.Spec(format: "RAW", millimetres: 24.3, location: .on, timestamp: true)

    @Test("Reads like a camera's top display, and says what's off as plainly as what's on")
    func line() {
        #expect(CaptureReadout.line(raw) == "RAW · 24 mm · location on · timestamp")
        var other = raw
        other.location = .off
        other.timestamp = false
        other.sensors = true
        other.manual = "1/250 · ISO 100"
        #expect(CaptureReadout.line(other) == "RAW · 24 mm · 1/250 · ISO 100 · location off · sensors · no timestamp")
        let audio = CaptureReadout.Spec(format: "WAV 24/48", location: .notAllowed, timestamp: true)
        #expect(CaptureReadout.line(audio) == "WAV 24/48 · location not allowed · timestamp")
        var searching = raw
        searching.location = .searching
        #expect(CaptureReadout.line(searching) == "RAW · 24 mm · finding location · timestamp", "never 'on' before there is a fix")
    }

    @Test("A zoom or a dial turn alone doesn't bring the line back; a different format, place or timestamp does")
    func trigger() {
        #expect(CaptureReadout.shouldShow(from: nil, to: raw))
        var zoomed = raw
        zoomed.millimetres = 77
        zoomed.manual = "1/60"
        #expect(!CaptureReadout.shouldShow(from: raw, to: zoomed))
        var stamped = raw
        stamped.timestamp = false
        #expect(CaptureReadout.shouldShow(from: raw, to: stamped))
        var jpeg = raw
        jpeg.format = "JPEG"
        #expect(CaptureReadout.shouldShow(from: raw, to: jpeg))
        var located = raw
        located.location = .searching
        #expect(CaptureReadout.shouldShow(from: raw, to: located))
    }

    @Test("Each manual control says what it does; unknown keys say nothing")
    func hints() {
        for key in ["manual", "focus", "shutter", "iso", "whiteBalance", "bias"] {
            #expect(CaptureReadout.hint(forControl: key)?.isEmpty == false, "\(key)")
        }
        #expect(CaptureReadout.hint(forControl: "nothing") == nil)
    }

    @Test("VoiceOver hears words, not separators")
    func spoken() {
        #expect(CaptureReadout.spoken("RAW · 24 mm · location on") == "RAW, 24 millimetres, location on")
    }
}
