import Foundation
import Testing
@testable import JackdawCore

@Suite("Self-timer and intervalometer")
struct CaptureSeriesTests {
    @Test("Photos are due from the start, never drifting, and stop at the planned count")
    func schedule() {
        let series = CaptureSeries(plan: .interval(seconds: 5, count: 3))
        #expect([1, 2, 3, 4].map(series.due) == [0, 5, 10, nil])
        #expect(series.due(0) == nil)
        let endless = CaptureSeries(plan: .interval(seconds: 60, count: nil))
        #expect(endless.due(1_000) == 59_940)
        let timer = CaptureSeries(plan: .selfTimer(seconds: 10))
        #expect(timer.due(1) == 10)
        #expect(timer.due(2) == nil)
    }

    @Test("Each photo signs the series id, its place, the interval and the planned count")
    func settings() {
        let id = UUID(uuidString: "6A0C9C55-3B3E-4F0B-9B57-8C2F5B1D0E11")!
        let series = CaptureSeries(id: id, plan: .interval(seconds: 30, count: 10))
        #expect(series.settings(index: 3) == [
            "series_id": "6a0c9c55-3b3e-4f0b-9b57-8c2f5b1d0e11",
            "series_index": "3",
            "series_interval_s": "30",
            "series_planned": "10"
        ])
        #expect(CaptureSeries(id: id, plan: .interval(seconds: 2, count: nil)).settings(index: 1)["series_planned"] == "until stopped")
        #expect(CaptureSeries(plan: .selfTimer(seconds: 3)).settings(index: 1) == ["self_timer": "3 s"])
    }

    @Test("Intervals read as seconds, minutes or hours")
    func labels() {
        #expect(CaptureSeries.intervals.map(CaptureSeries.label) == ["2 s", "5 s", "10 s", "15 s", "30 s", "1 min", "2 min", "5 min", "10 min", "15 min", "30 min", "1 h"])
        #expect(CaptureSeries.label(seconds: 90) == "90 s")
        #expect(CaptureSeries.spoken(seconds: 1) == "1 second")
        #expect(CaptureSeries.spoken(seconds: 120) == "2 minutes")
        #expect(CaptureSeries.spoken(seconds: 3600) == "1 hour")
    }
}
