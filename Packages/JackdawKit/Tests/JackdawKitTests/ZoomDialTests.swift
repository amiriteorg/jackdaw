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

    @Test("A drag near a lens rests on it; between lenses it is left where it is")
    func detents() {
        let stops = [0.5, 1, 2, 4]
        #expect(ZoomDial.detent(1.03, stops: stops) == 1)
        #expect(ZoomDial.detent(0.97, stops: stops) == 1)
        #expect(ZoomDial.detent(3.9, stops: stops) == 4)
        #expect(ZoomDial.detent(1.4, stops: stops) == 1.4)
        #expect(ZoomDial.detent(6, stops: stops) == 6)
        #expect(ZoomDial.detent(1.2, stops: []) == 1.2)
    }
}
