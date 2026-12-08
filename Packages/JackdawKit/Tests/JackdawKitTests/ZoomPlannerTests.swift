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

@Suite("Zoom across lenses")
struct ZoomAcrossLensesTests {
    let ultra = ZoomPlanner.Lens(id: "ultra", factor: 0.5, maxDigital: 8)
    let wide = ZoomPlanner.Lens(id: "wide", factor: 1, maxDigital: 10)
    let tele = ZoomPlanner.Lens(id: "tele", factor: 3, maxDigital: 10)
    var lenses: [ZoomPlanner.Lens] { [ultra, wide, tele] }

    @Test("Mid-pinch the lens follows the zoom, with a 3% margin before going back")
    func pinchLens() {
        // Zooming in: tele as soon as 3× is reached.
        #expect(ZoomPlanner.pinchLens(zoom: 2.99, current: wide, lenses: lenses) == wide)
        #expect(ZoomPlanner.pinchLens(zoom: 3.0, current: wide, lenses: lenses) == tele)
        // Zooming out of tele: stays until 3% below 3×, then wide.
        #expect(ZoomPlanner.pinchLens(zoom: 2.95, current: tele, lenses: lenses) == tele)
        #expect(ZoomPlanner.pinchLens(zoom: 2.9, current: tele, lenses: lenses) == wide)
        // Below the main lens: the ultra wide, after the margin.
        #expect(ZoomPlanner.pinchLens(zoom: 0.98, current: wide, lenses: lenses) == wide)
        #expect(ZoomPlanner.pinchLens(zoom: 0.8, current: wide, lenses: lenses) == ultra)
        // A jump straight across: the planned lens.
        #expect(ZoomPlanner.pinchLens(zoom: 6, current: ultra, lenses: lenses) == tele)
    }

    @Test("Virtual camera: device factor 1 is the ultra wide, 0.5× against the main lens")
    func virtualMapping() throws {
        let v = try #require(VirtualZoom(switchOvers: [2, 6], wideIndex: 1, maxDeviceZoom: 123))
        #expect(v.baseZoom == 0.5)
        #expect(v.deviceZoom(for: 0.5) == 1)
        #expect(v.deviceZoom(for: 1) == 2)
        #expect(v.deviceZoom(for: 3) == 6)
        #expect(v.zoom(forDevice: 6) == 3)
        #expect(v.range == 0.5...15)               // 3× tele with 5× digital
        #expect(v.deviceZoom(for: 40) == 30)
        #expect(v.deviceZoom(for: 0.1) == 1)
        #expect(v.lensIndex(forDevice: 1.9) == 0)
        #expect(v.lensIndex(forDevice: 2) == 1)
        #expect(v.lensIndex(forDevice: 5.99) == 1)
        #expect(v.lensIndex(forDevice: 6) == 2)
        #expect(v.range(onLens: 1) == 1...5)
    }

    @Test("Dual camera without an ultra wide: device factor 1 is the main lens")
    func dualCamera() throws {
        let v = try #require(VirtualZoom(switchOvers: [2], wideIndex: 0, maxDeviceZoom: 16))
        #expect(v.baseZoom == 1)
        #expect(v.range == 1...10)
        #expect(VirtualZoom(switchOvers: [6, 2], wideIndex: 1, maxDeviceZoom: 10) == nil)
        #expect(VirtualZoom(switchOvers: [2], wideIndex: 2, maxDeviceZoom: 10) == nil)
    }
}
