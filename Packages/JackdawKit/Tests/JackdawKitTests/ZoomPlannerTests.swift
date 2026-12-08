import Testing
@testable import JackdawCore

@Suite("Zoom planning")
struct ZoomPlannerTests {
    let lenses = [
        ZoomPlanner.Lens(id: "ultra", factor: 0.5, maxDigital: 8),
        ZoomPlanner.Lens(id: "wide", factor: 1, maxDigital: 10),
        ZoomPlanner.Lens(id: "tele", factor: 4, maxDigital: 10),
    ]

    @Test("The longest lens that reaches the zoom is used; the rest is a digital crop")
    func prefersOptics() throws {
        let cases: [(Double, String, Double)] = [
            (0.5, "ultra", 1), (0.8, "ultra", 1.6), (1, "wide", 1), (2, "wide", 2),
            (3.9, "wide", 3.9), (4, "tele", 1), (6, "tele", 1.5), (3.995, "tele", 1),
        ]
        for (zoom, lens, device) in cases {
            let plan = try #require(ZoomPlanner.plan(zoom: zoom, lenses: lenses))
            #expect(plan.lens.id == lens, "\(zoom)")
            #expect(abs(plan.deviceZoom - device) < 0.001, "\(zoom)")
        }
    }

    @Test("Zoom is clamped to what the lenses can do, digital zoom to 5×")
    func clamped() throws {
        #expect(ZoomPlanner.range(lenses) == 0.5...20)
        #expect(try #require(ZoomPlanner.plan(zoom: 0.1, lenses: lenses)).zoom == 0.5)
        #expect(try #require(ZoomPlanner.plan(zoom: 99, lenses: lenses)).zoom == 20)
        #expect(ZoomPlanner.plan(zoom: 2, lenses: []) == nil)
    }

    @Test("While recording the lens stays; only its digital zoom moves")
    func sameLens() {
        let tele = lenses[2]
        #expect(ZoomPlanner.plan(zoom: 2, on: tele).deviceZoom == 1)
        #expect(ZoomPlanner.plan(zoom: 8, on: tele).deviceZoom == 2)
    }

    @Test("Stops: each lens, plus 2× from the main lens when no lens is near 2×")
    func stops() {
        #expect(ZoomPlanner.stops(lenses) == [0.5, 1, 2, 4])
        let withTwo = [lenses[1], ZoomPlanner.Lens(id: "t2", factor: 2, maxDigital: 5)]
        #expect(ZoomPlanner.stops(withTwo) == [1, 2])
        #expect(ZoomPlanner.label(0.5) == ".5")
        #expect(ZoomPlanner.label(2) == "2")
        #expect(ZoomPlanner.label(2.63) == "2.6")
    }
}
