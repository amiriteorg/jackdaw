import CoreMotion
import JackdawKit
import Observation
import SwiftUI
import UIKit

/// The light the glass catches. As the phone tilts, the sheen and rim of the panes (and of the
/// glass before iOS 26, whose own Liquid Glass lights itself) move a few degrees toward the
/// world's up (`CatchLight`). Gravity comes from the shared `MotionHub` at about 30 Hz,
/// smoothed, and only while some lit glass is on screen, the app is in front, Reduce Motion is
/// off and Low Power Mode is off; otherwise the light rests where the design puts it.
@MainActor @Observable
final class GlassLight {
    static let shared = GlassLight()

    private(set) var tilt = CatchLight.Tilt.level

    @ObservationIgnored private var visible = 0
    @ObservationIgnored private var reading: UUID?
    @ObservationIgnored private var smoother = Level.Smoother(weight: 0.18)
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var appActive = UIApplication.shared.applicationState == .active

    private init() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [UIAccessibility.reduceMotionStatusDidChangeNotification,
                                          .NSProcessInfoPowerStateDidChange,
                                          UIApplication.didBecomeActiveNotification,
                                          UIApplication.willResignActiveNotification]
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let name = note.name
                MainActor.assumeIsolated {
                    if name == UIApplication.didBecomeActiveNotification { self?.appActive = true }
                    if name == UIApplication.willResignActiveNotification { self?.appActive = false }
                    self?.update()
                }
            })
        }
    }

    /// A lit surface came on screen, or left it.
    func appeared() { visible += 1; update() }
    func disappeared() { visible = max(0, visible - 1); update() }

    private var wanted: Bool {
        visible > 0 && appActive && !UIAccessibility.isReduceMotionEnabled && !ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    private func update() {
        if wanted, reading == nil {
            reading = MotionHub.shared.start(interval: 1.0 / 30) { [weak self] gravity in
                self?.read(gravity)
            }
        } else if !wanted, reading != nil {
            MotionHub.shared.stop(reading)
            reading = nil
            smoother = Level.Smoother(weight: 0.18)
            if tilt != .level {
                withAnimation(.easeOut(duration: 0.4)) { tilt = .level }
            }
        }
    }

    private func read(_ gravity: CMAcceleration) {
        let g = smoother.add(x: gravity.x, y: gravity.y, z: gravity.z)
        let next = CatchLight.tilt(gravityX: g.x, gravityY: g.y, gravityZ: g.z)
        // Redraw only for a change someone could see.
        if next.differs(from: tilt) { tilt = next }
    }
}

/// A top-lit gradient whose light follows `GlassLight`, drawn by `content` from the gradient's
/// start and end points for this shape's size.
struct CaughtLight<Content: View>: View {
    @ViewBuilder var content: (_ start: UnitPoint, _ end: UnitPoint) -> Content

    var body: some View {
        GeometryReader { proxy in
            let points = CatchLight.points(for: GlassLight.shared.tilt,
                                           width: proxy.size.width, height: proxy.size.height)
            content(UnitPoint(x: points.start.x, y: points.start.y), UnitPoint(x: points.end.x, y: points.end.y))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { GlassLight.shared.appeared() }
        .onDisappear { GlassLight.shared.disappeared() }
    }
}
