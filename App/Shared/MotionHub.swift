import CoreMotion
import Foundation

/// One `CMMotionManager` for the readers that only need where gravity points: how the phone
/// is held (`DeviceOrientation`) and the light on the glass (`GlassLight`). Apple asks for a
/// single motion manager per app, and two of them streaming at once cost twice the power.
/// The hub runs device motion at the fastest rate any reader asked for and passes each reader
/// samples no faster than its own rate. Readings stay in memory.
@MainActor
final class MotionHub {
    static let shared = MotionHub()

    private struct Reader {
        let interval: TimeInterval
        var last: TimeInterval
        let handler: @MainActor (CMAcceleration) -> Void
    }

    private let manager = CMMotionManager()
    private var readers: [UUID: Reader] = [:]

    var isAvailable: Bool { manager.isDeviceMotionAvailable }

    /// Starts gravity readings for `handler`, at most every `interval` seconds. Keep the token
    /// and pass it to `stop` when done.
    func start(interval: TimeInterval, handler: @escaping @MainActor (CMAcceleration) -> Void) -> UUID {
        let token = UUID()
        readers[token] = Reader(interval: interval, last: 0, handler: handler)
        reconfigure()
        return token
    }

    func stop(_ token: UUID?) {
        guard let token, readers.removeValue(forKey: token) != nil else { return }
        reconfigure()
    }

    private func reconfigure() {
        guard manager.isDeviceMotionAvailable else { return }
        guard let fastest = readers.values.map(\.interval).min() else {
            manager.stopDeviceMotionUpdates()
            return
        }
        manager.deviceMotionUpdateInterval = fastest
        guard !manager.isDeviceMotionActive else { return }
        manager.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let data else { return }
            let gravity = data.gravity
            let time = data.timestamp
            MainActor.assumeIsolated { self?.deliver(gravity, at: time) }
        }
    }

    private func deliver(_ gravity: CMAcceleration, at time: TimeInterval) {
        for (token, reader) in readers where time - reader.last >= reader.interval * 0.9 {
            readers[token]?.last = time
            reader.handler(gravity)
        }
    }
}
