import CoreMotion
import SwiftUI
import UIKit

/// How the phone is held. The capture screen stays laid out in portrait, like the Camera app;
/// photos and video are turned to match the phone, and the controls' icons turn to stay
/// upright.
///
/// Read from gravity, not from the interface orientation: the screen is portrait-only, and
/// with Portrait Orientation Lock on the system reports portrait however the phone is held.
/// Lying flat keeps the last orientation. Gravity readings stay in memory.
@MainActor @Observable
final class DeviceOrientation {
    private(set) var orientation: UIDeviceOrientation = .portrait
    /// Gravity comes from the shared motion manager (`MotionHub`), not one of our own.
    private var reading: UUID?
    private var forced = false

    init() {
        #if DEBUG
        // UI tests: the Simulator has no motion sensors.
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-JackdawOrientation"), index + 1 < arguments.count {
            forced = true
            orientation = arguments[index + 1] == "landscapeLeft" ? .landscapeLeft
                : arguments[index + 1] == "landscapeRight" ? .landscapeRight : .portrait
        }
        // Turns between portrait and landscape every two seconds, to watch the turn itself.
        if arguments.contains("-JackdawOrientationCycle") {
            forced = true
            Task { @MainActor [weak self] in
                while let self {
                    try? await Task.sleep(for: .seconds(2))
                    self.orientation = self.orientation == .portrait ? .landscapeLeft : .portrait
                }
            }
        }
        #endif
    }

    /// Follows the phone while the capture screen is in front.
    func setActive(_ active: Bool) {
        guard !forced, MotionHub.shared.isAvailable else { return }
        if active, reading == nil {
            reading = MotionHub.shared.start(interval: 0.1) { [weak self] gravity in
                let next = Self.orientation(gravityX: gravity.x, gravityY: gravity.y, gravityZ: gravity.z)
                if let next, next != self?.orientation { self?.orientation = next }
            }
        } else if !active {
            MotionHub.shared.stop(reading)
            reading = nil
        }
    }

    /// The orientation gravity shows, or nil when the phone lies flat or sits between two
    /// orientations (within 35° of one is needed, so it doesn't flicker at 45°).
    nonisolated static func orientation(gravityX x: Double, gravityY y: Double, gravityZ z: Double) -> UIDeviceOrientation? {
        guard abs(z) < 0.8 else { return nil }
        let angle = atan2(-x, -y) * 180 / .pi  // 0 upright, 90 top to the left
        let targets: [(Double, UIDeviceOrientation)] = [(0, .portrait), (90, .landscapeLeft), (-90, .landscapeRight), (180, .portraitUpsideDown), (-180, .portraitUpsideDown)]
        return targets.first { abs(angle - $0.0) < 35 }?.1
    }

    var isLandscape: Bool { orientation.isLandscape }

    /// The back camera's rotation for an upright picture: 90 in portrait, 0 or 180 on its side.
    var captureAngle: CGFloat {
        switch orientation {
        case .landscapeLeft: 0
        case .landscapeRight: 180
        case .portraitUpsideDown: 270
        default: 90
        }
    }

    /// How far to turn an icon on the portrait screen so it reads upright.
    var iconAngle: Angle {
        switch orientation {
        case .landscapeLeft: .degrees(90)
        case .landscapeRight: .degrees(-90)
        case .portraitUpsideDown: .degrees(180)
        default: .zero
        }
    }
}

extension View {
    /// Keeps an icon upright as the phone turns: a turn with Motion.media, or with Reduce
    /// Motion simply the new way up.
    func upright(_ orientation: DeviceOrientation) -> some View {
        modifier(Upright(angle: orientation.iconAngle))
    }
}

private struct Upright: ViewModifier {
    let angle: Angle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .rotationEffect(angle)
            .animation(reduceMotion ? nil : Theme.Motion.media.animation, value: angle)
    }
}
