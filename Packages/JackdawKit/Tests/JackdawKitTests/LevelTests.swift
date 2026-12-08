import Foundation
import Testing
@testable import JackdawCore

@Suite("Viewfinder level")
struct LevelTests {
    /// Gravity for a phone held up and rolled `degrees` clockwise from upright portrait.
    func rolled(_ degrees: Double) -> (Double, Double, Double) {
        let r = degrees * .pi / 180
        return (sin(r), -cos(r), 0)
    }

    func horizon(_ g: (Double, Double, Double)) throws -> (line: Double, off: Double) {
        guard case .horizon(let line, let off) = try #require(Level.reading(x: g.0, y: g.1, z: g.2)) else {
            Issue.record("expected a horizon reading")
            return (.nan, .nan)
        }
        return (line, off)
    }

    @Test("Upright portrait: the line lies flat and turns against the roll")
    func portrait() throws {
        let level = try horizon(rolled(0))
        #expect(abs(level.line) < 1e-9 && abs(level.off) < 1e-9)
        let tipped = try horizon(rolled(5))
        #expect(abs(tipped.line + 5) < 1e-9)
        #expect(abs(tipped.off - 5) < 1e-9)
    }

    @Test("On its side the line runs along the screen's long edge, where the horizon is")
    func landscape() throws {
        // Top to the right (rolled 90° clockwise), and top to the left.
        let right = try horizon(rolled(90))
        #expect(abs(abs(right.line) - 90) < 1e-9, "line \(right.line)")
        #expect(abs(right.off) < 1e-9)
        let left = try horizon(rolled(-87))
        #expect(abs(left.line - 87) < 1e-9, "line \(left.line)")
        #expect(abs(left.off - 3) < 1e-9, "3° clockwise of landscape")
        let upsideDown = try horizon(rolled(178))
        #expect(abs(upsideDown.line + 178) < 1e-9 || abs(upsideDown.line - 182) < 1e-9, "line \(upsideDown.line)")
    }

    @Test("Pointed at the floor it reads as a two-axis level, with a gap before it switches back")
    func flat() throws {
        let down = try #require(Level.reading(x: 0.05, y: -0.02, z: -0.998))
        guard case .flat(let right, let top) = down else { Issue.record("expected flat"); return }
        #expect(abs(right - asin(0.05 / sqrt(0.0025 + 0.0004 + 0.996004)) * 180 / .pi) < 1e-9)
        #expect(top < 0)
        // 0.86 of a g along z: still held up coming from upright, still flat coming from flat.
        let between = (x: 0.0, y: -0.51, z: -0.86)
        if case .flat = try #require(Level.reading(x: between.x, y: between.y, z: between.z, wasFlat: false)) { Issue.record("flipped to flat early") }
        if case .horizon = try #require(Level.reading(x: between.x, y: between.y, z: between.z, wasFlat: true)) { Issue.record("flipped back early") }
        #expect(Level.reading(x: 0, y: 0, z: 0) == nil)
    }

    @Test("Level is sticky: 1° to arrive, 1.5° to leave")
    func hysteresis() {
        let reading = Level.Reading.horizon(lineAngle: -1.2, offLevel: 1.2)
        #expect(!Level.isLevel(reading, wasLevel: false))
        #expect(Level.isLevel(reading, wasLevel: true))
        #expect(Level.isLevel(.flat(right: 0.5, top: 0.5), wasLevel: false))
    }

    @Test("Smoothing follows a step without overshoot")
    func smoothing() {
        var smoother = Level.Smoother()
        _ = smoother.add(x: 0, y: -1, z: 0)
        var last = 0.0
        for _ in 0..<30 {
            let g = smoother.add(x: 1, y: 0, z: 0)
            #expect(g.x >= last && g.x <= 1)
            last = g.x
        }
        #expect(last > 0.99)
    }
}
