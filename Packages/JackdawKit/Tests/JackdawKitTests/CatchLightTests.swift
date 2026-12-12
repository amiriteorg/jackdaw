import Foundation
import Testing
@testable import JackdawKit

@Suite("Light on the glass")
struct CatchLightTests {
    func rolled(_ degrees: Double, back: Double = 30) -> CatchLight.Tilt {
        let r = degrees * .pi / 180, b = back * .pi / 180
        return CatchLight.tilt(gravityX: sin(r) * cos(b), gravityY: -cos(r) * cos(b), gravityZ: -sin(b))
    }

    @Test("Held at a reading angle the light sits where the design puts it")
    func neutral() {
        let tilt = rolled(0)
        #expect(abs(tilt.degrees) < 1e-9)
        #expect(abs(tilt.lift) < 1e-9)
        let points = CatchLight.points(for: tilt, width: 300, height: 120)
        #expect(abs(points.start.x - 0.5) < 1e-9 && abs(points.start.y) < 1e-9)
        #expect(abs(points.end.x - 0.5) < 1e-9 && abs(points.end.y - 1) < 1e-9)
    }

    @Test("It follows the roll by a few degrees at most, toward the world's up")
    func fewDegrees() {
        #expect(rolled(10).degrees > 0, "rolled clockwise, the light moves toward the upper left")
        #expect(rolled(-10).degrees < 0)
        for degrees in stride(from: -180.0, through: 180, by: 15) {
            let tilt = rolled(degrees, back: degrees)
            #expect(abs(tilt.degrees) <= CatchLight.maxDegrees + 1e-9)
            #expect(abs(tilt.lift) <= CatchLight.maxLift + 1e-9)
        }
        #expect(CatchLight.tilt(gravityX: .nan, gravityY: 0, gravityZ: 0) == .level)
    }

    @Test("The turn is the same angle on a wide card as on a tall one")
    func aspectCorrect() {
        let tilt = CatchLight.Tilt(degrees: 3, lift: 0.01)
        for (width, height) in [(340.0, 90.0), (60.0, 60.0), (80.0, 400.0)] {
            let p = CatchLight.points(for: tilt, width: width, height: height)
            let dx = (p.end.x - p.start.x) * width, dy = (p.end.y - p.start.y) * height
            #expect(abs(atan2(dx, dy) * 180 / .pi - 3) < 1e-9, "\(width)×\(height)")
            #expect(abs(p.start.y - 0.01) < 1e-12)
        }
        // Past the limit it is held at the limit.
        let wild = CatchLight.points(for: .init(degrees: 40, lift: 1), width: 100, height: 100)
        #expect(abs(atan2(wild.end.x - wild.start.x, wild.end.y - wild.start.y) * 180 / .pi - CatchLight.maxDegrees) < 1e-9)
        #expect(abs(wild.start.y - CatchLight.maxLift) < 1e-12)
    }

    @Test("Changes too small to see don't redraw")
    func threshold() {
        #expect(!CatchLight.Tilt(degrees: 1, lift: 0).differs(from: .init(degrees: 1.01, lift: 0.0001)))
        #expect(CatchLight.Tilt(degrees: 1, lift: 0).differs(from: .init(degrees: 1.2, lift: 0)))
    }
}
