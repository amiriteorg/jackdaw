import CoreMotion
import SwiftUI

/// A horizon line across the middle of the viewfinder that tilts with the phone and turns
/// yellow when level, for straight documentation shots. Works in portrait and with the
/// phone on its side; hidden when the phone points at the floor or the sky, where roll means
/// nothing. Motion data stays in memory and is not written to any file.
struct HorizonLevel: View {
    @State private var motion = CMMotionManager()
    /// Degrees off level, the nearer of portrait or landscape.
    @State private var tilt: Double?

    static let tolerance = 1.0

    var body: some View {
        GeometryReader { proxy in
            if let tilt {
                let level = abs(tilt) < Self.tolerance
                let color = level ? Theme.attention : Color.white.opacity(0.75)
                ZStack {
                    // Fixed reference ticks either side.
                    HStack {
                        Rectangle().frame(width: 18, height: 1.5)
                        Spacer()
                        Rectangle().frame(width: 18, height: 1.5)
                    }
                    .frame(width: proxy.size.width * 0.62)
                    .foregroundStyle(color)
                    Rectangle()
                        .fill(color)
                        .frame(width: proxy.size.width * 0.5, height: level ? 2 : 1.5)
                        .rotationEffect(.degrees(level ? 0 : -tilt))
                }
                .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                .animation(.linear(duration: 0.08), value: tilt)
                .onChange(of: level) { _, now in if now { UISelectionFeedbackGenerator().selectionChanged() } }
            }
        }
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel("Level")
        .accessibilityValue(tilt.map { abs($0) < Self.tolerance ? "Level" : String(format: "%.0f degrees off", abs($0)) } ?? "Unavailable")
        .onAppear(perform: start)
        .onDisappear { motion.stopDeviceMotionUpdates() }
    }

    private func start() {
        guard motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 1 / 30
        motion.startDeviceMotionUpdates(to: .main) { data, _ in
            guard let g = data?.gravity else { return }
            tilt = Self.tilt(gravityX: g.x, gravityY: g.y, gravityZ: g.z)
        }
    }

    /// Roll in degrees off the nearest of portrait or landscape, or nil when the phone is
    /// close to flat.
    static func tilt(gravityX x: Double, gravityY y: Double, gravityZ z: Double) -> Double? {
        guard abs(z) < 0.85 else { return nil }
        let angle = atan2(x, -y) * 180 / .pi
        return angle - (angle / 90).rounded() * 90
    }
}
