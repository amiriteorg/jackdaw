import SwiftUI

/// The dictaphone's face: a sphere of dots that breathes with the input level. Idle, it
/// turns slowly; recording, the surface ripples with the voice. Monochrome, so it never
/// competes with the red record state. Holds still under Reduce Motion.
struct DotOrb: View {
    /// Input level, 0…1.
    var level: Float
    var active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let points: [SIMD3<Double>] = {
        // Fibonacci sphere: evenly spread points.
        let count = 900
        let golden = Double.pi * (3 - 5.0.squareRoot())
        return (0..<count).map { i in
            let y = 1 - (Double(i) / Double(count - 1)) * 2
            let r = (1 - y * y).squareRoot()
            let theta = golden * Double(i)
            return SIMD3(cos(theta) * r, y, sin(theta) * r)
        }
    }()

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { timeline in
            let t = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, size in
                let radius = min(size.width, size.height) * 0.42
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let spin = t * (active ? 0.35 : 0.12)
                let amp = active ? 0.04 + Double(level) * 0.22 : 0.015
                for p in Self.points {
                    // Rotate about Y, tilt about X.
                    let x1 = p.x * cos(spin) + p.z * sin(spin)
                    let z1 = -p.x * sin(spin) + p.z * cos(spin)
                    let y2 = p.y * cos(0.35) - z1 * sin(0.35)
                    let z2 = p.y * sin(0.35) + z1 * cos(0.35)
                    // Ripple the radius along latitude, driven by the level.
                    let ripple = 1 + amp * sin(p.y * 9 + t * 4) * (0.6 + 0.4 * sin(p.x * 5 - t * 2))
                    let depth = (z2 + 1) / 2              // 0 back … 1 front
                    let lit = max(0, (-x1 * 0.5 - y2 * 0.6 + z2 * 0.62))  // light from upper left
                    let alpha = 0.12 + 0.88 * depth * (0.35 + 0.65 * lit)
                    let dot = 0.8 + 1.6 * depth
                    let point = CGPoint(x: center.x + x1 * radius * ripple, y: center.y + y2 * radius * ripple)
                    context.fill(Path(ellipseIn: CGRect(x: point.x - dot / 2, y: point.y - dot / 2, width: dot, height: dot)),
                                 with: .color(.white.opacity(alpha)))
                }
            }
        }
        .accessibilityHidden(true)
    }
}
