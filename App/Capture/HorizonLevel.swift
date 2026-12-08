import CoreMotion
import JackdawKit
import SwiftUI

/// The viewfinder level. Held up, a horizon line that turns with the phone, in portrait or on
/// its side, and goes yellow when level. Pointed at the floor or a table, two crosshairs that
/// meet when the phone is flat, for documents and objects shot square on. Motion data stays
/// in memory and is not written to any file.
struct HorizonLevel: View {
    @State private var motion = CMMotionManager()
    @State private var reading: Level.Reading?
    @State private var level = false
    @State private var smoother = Level.Smoother()

    var body: some View {
        GeometryReader { proxy in
            let color = level ? Theme.attention : Color.white.opacity(0.8)
            switch reading {
            case .horizon(let lineAngle, let off):
                // Turn the whole level to the nearest orientation; the line then turns by the
                // few degrees the phone is off.
                let quadrant = lineAngle + off
                let sideways = abs(abs(quadrant.truncatingRemainder(dividingBy: 180)) - 90) < 1
                let span = sideways ? proxy.size.height : proxy.size.width
                ZStack {
                    HStack {
                        Rectangle().frame(width: 18, height: 1.5)
                        Spacer()
                        Rectangle().frame(width: 18, height: 1.5)
                    }
                    .frame(width: span * 0.62)
                    Rectangle()
                        .frame(width: span * 0.5, height: level ? 2 : 1.5)
                        .rotationEffect(.degrees(level ? 0 : -off))
                }
                .foregroundStyle(color)
                .rotationEffect(.degrees(quadrant))
                .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
            case .flat(let right, let top):
                let reach = min(proxy.size.width, proxy.size.height) * 0.18
                let dx = max(-reach, min(reach, right * 6)), dy = max(-reach, min(reach, -top * 6))
                ZStack {
                    Crosshair(size: 30).stroke(Color.white.opacity(0.55), lineWidth: 1)
                    Crosshair(size: 22)
                        .stroke(color, lineWidth: level ? 2 : 1.5)
                        .offset(x: level ? 0 : dx, y: level ? 0 : dy)
                }
                .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
            case nil:
                EmptyView()
            }
        }
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.12), value: level)
        .onChange(of: level) { _, now in if now { UISelectionFeedbackGenerator().selectionChanged() } }
        .accessibilityElement()
        .accessibilityLabel("Level")
        .accessibilityValue(description)
        .onAppear(perform: start)
        .onDisappear { motion.stopDeviceMotionUpdates() }
    }

    private var description: String {
        guard let reading else { return "Unavailable" }
        if level { return "Level" }
        let off = String(format: "%.0f degrees off", reading.error)
        if case .flat = reading { return "Flat level, " + off }
        return off
    }

    private func start() {
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 1 / 60
        motion.startDeviceMotionUpdates(to: .main) { data, _ in
            guard let g = data?.gravity else { return }
            MainActor.assumeIsolated { update(x: g.x, y: g.y, z: g.z) }
        }
    }

    private func update(x: Double, y: Double, z: Double) {
        let s = smoother.add(x: x, y: y, z: z)
        let wasFlat = if case .flat = reading { true } else { false }
        guard let next = Level.reading(x: s.x, y: s.y, z: s.z, wasFlat: wasFlat) else { return }
        reading = next
        let nowLevel = Level.isLevel(next, wasLevel: level)
        if nowLevel != level { level = nowLevel }
    }
}

/// A plus inside a ring.
private struct Crosshair: Shape {
    let size: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let c = CGPoint(x: rect.midX, y: rect.midY), r = size / 2
        path.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: size, height: size))
        path.move(to: CGPoint(x: c.x - r * 0.45, y: c.y)); path.addLine(to: CGPoint(x: c.x + r * 0.45, y: c.y))
        path.move(to: CGPoint(x: c.x, y: c.y - r * 0.45)); path.addLine(to: CGPoint(x: c.x, y: c.y + r * 0.45))
        return path
    }
}
