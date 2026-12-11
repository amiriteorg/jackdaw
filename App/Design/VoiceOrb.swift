import SwiftUI

/// The dictaphone's face: a lens of Liquid Glass with the voice running through it. Three
/// soft waves cross the screen behind the glass, crisp outside it and diffused within, and
/// swell with the input level; a light behind the lens brightens with it. Idle, they lie almost flat and drift. Monochrome, so it never
/// competes with the red record state. Holds still under Reduce Motion.
struct VoiceOrb: View {
    /// Input level, 0…1.
    var level: Float
    var active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Height, phase speed, frequency and opacity of each wave, the strongest first.
    private static let waves: [(height: Double, speed: Double, frequency: Double, opacity: Double)] = [
        (1, 1.6, 1.4, 0.9), (0.6, -1.1, 2.1, 0.5), (0.35, 2.3, 3.2, 0.3)
    ]

    var body: some View {
        GeometryReader { proxy in
            let diameter = min(proxy.size.width, proxy.size.height) * 0.78
            ZStack {
                TimelineView(.animation(paused: reduceMotion)) { timeline in
                    let t = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
                    Canvas { context, size in
                        let mid = size.height / 2
                        let amplitude = active ? 4 + Double(level) * size.height * 0.32 : 2.5
                        for wave in Self.waves {
                            var path = Path()
                            for step in 0...120 {
                                let u = Double(step) / 120
                                // Tapered at both ends so the waves enter and leave softly.
                                let envelope = sin(.pi * u)
                                let y = mid + amplitude * wave.height * envelope
                                    * sin(u * .pi * 2 * wave.frequency + t * wave.speed)
                                let point = CGPoint(x: u * size.width, y: y)
                                if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
                            }
                            context.stroke(path, with: .color(Theme.primary.opacity(wave.opacity)),
                                           style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                        }
                    }
                }
                // Light behind the lens for the glass to catch; it brightens with the voice.
                Circle()
                    .fill(RadialGradient(colors: [Theme.tint.opacity(active ? 0.35 + Double(level) * 0.45 : 0.22), .clear],
                                         center: .center, startRadius: 0, endRadius: diameter * 0.55))
                    .frame(width: diameter * 1.1, height: diameter * 1.1)
                    .animation(.easeOut(duration: 0.12), value: level)
                // Untinted, so the waves and the light show through.
                Color.clear
                    .frame(width: diameter, height: diameter)
                    .glass(Circle())
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .accessibilityHidden(true)
    }
}
