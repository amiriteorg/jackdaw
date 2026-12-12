import Testing
@testable import JackdawCore

@Suite("Zoom dial")
struct ZoomDialTests {
    let dial = ZoomDial(range: 0.5...20, width: 320)

    @Test("Dragging right zooms in, as the stops read left to right")
    func rightZoomsIn() {
        #expect(dial.dragged(from: 1, by: 40) > 1)
        #expect(dial.dragged(from: 1, by: -40) < 1)
    }

    @Test("The mark under the finger stays under it")
    func followsTheFinger() {
        for start in [0.5, 1, 2.6, 7] {
            for distance in [-60.0, -10, 15, 80] {
                let expected = min(max(dial.position(of: start) + distance, 0), dial.width)
                #expect(abs(dial.position(of: dial.dragged(from: start, by: distance)) - expected) < 0.001, "\(start) \(distance)")
            }
        }
    }

    @Test("Positions and zooms round-trip; each doubling takes the same distance; ends clamp")
    func scale() {
        #expect(dial.position(of: 0.5) == 0)
        #expect(abs(dial.position(of: 20) - 320) < 0.001)
        for zoom in [0.5, 0.8, 1, 3, 12.5, 20] {
            #expect(abs(dial.zoom(at: dial.position(of: zoom)) - zoom) < 0.0001, "\(zoom)")
        }
        let doubling = dial.position(of: 2) - dial.position(of: 1)
        #expect(abs(dial.position(of: 8) - dial.position(of: 4) - doubling) < 0.001)
        #expect(dial.dragged(from: 1, by: 10_000) == 20)
        #expect(dial.dragged(from: 1, by: -10_000) == 0.5)
        #expect(dial.position(of: 99) == 320)
    }

    @Test("The Camera Control steps through the lenses exactly, in labels that all differ")
    func controlStops() {
        let stops = ZoomPlanner.controlStops(range: 0.5...15, marks: [0.5, 1, 2, 4])
        #expect(stops == stops.sorted())
        #expect(stops.first == 0.5 && stops.last == 15)
        for mark in [0.5, 1, 2, 4] { #expect(stops.contains(mark), "\(mark)") }
        #expect(Set(stops.map(ZoomPlanner.label)).count == stops.count)
        // A short swipe crosses the whole range, as the Camera app's zoom does: about a dozen
        // detents, each a similar change in framing (no step much bigger than 1.5×). A stop
        // every tenth meant swiping through ~65 detents.
        #expect(stops.count <= 13, "\(stops)")
        for (a, b) in zip(stops, stops.dropFirst()) { #expect(b / a <= 1.55, "\(a) → \(b)") }
        #expect(stops.contains(0.7) && stops.contains(1.5) && stops.contains(10))
        // A phone that zooms to 25×: still a short swipe end to end.
        let long = ZoomPlanner.controlStops(range: 0.5...25, marks: [0.5, 1, 2, 4, 8])
        #expect(long.count <= 16, "\(long)")
        for mark in [0.5, 1, 2, 4, 8] { #expect(long.contains(mark), "\(mark)") }
        // A round stop right next to a lens gives way to the lens: no 7× beside an 8× lens.
        #expect(!long.contains(7))
        // A range that starts between tenths (a lens at 0.52×) keeps its exact end.
        let odd = ZoomPlanner.controlStops(range: 0.52...5, marks: [0.52, 1])
        #expect(odd.first == 0.52 && odd.last == 5 && odd.contains(1))
    }
}
