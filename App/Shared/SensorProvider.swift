import CoreLocation
import CoreMotion
import Foundation
import JackdawCore
import Observation

/// Streams barometric pressure and device attitude while environmental sensor recording is on
/// and the capture screen is in front, so shutter release takes a fresh snapshot without
/// waiting.
@MainActor @Observable
final class SensorProvider {
    private let motion = CMMotionManager()
    private let altimeter = CMAltimeter()
    private var active = false

    private(set) var barometricPressureHPa: Double?
    private(set) var pitchDegrees: Double?
    private(set) var rollDegrees: Double?
    private(set) var yawDegrees: Double?
    private(set) var quaternion: [Double]?
    private(set) var referenceFrame: String?

    func setEnabled(_ enabled: Bool) {
        guard enabled != active else { return }
        active = enabled
        if enabled {
            start()
        } else {
            stop()
        }
    }

    private func start() {
        if motion.isDeviceMotionAvailable {
            motion.deviceMotionUpdateInterval = 0.1
            let frame: CMAttitudeReferenceFrame = CMMotionManager.availableAttitudeReferenceFrames().contains(.xTrueNorthZVertical)
                ? .xTrueNorthZVertical
                : .xMagneticNorthZVertical
            referenceFrame = frame == .xTrueNorthZVertical ? "xTrueNorthZVertical" : "xMagneticNorthZVertical"
            motion.startDeviceMotionUpdates(using: frame, to: .main) { [weak self] data, _ in
                guard let attitude = data?.attitude else { return }
                let deg = 180.0 / Double.pi
                let p = attitude.pitch * deg
                let r = attitude.roll * deg
                let y = attitude.yaw * deg
                let q = attitude.quaternion
                let wxyz = [q.w, q.x, q.y, q.z]
                MainActor.assumeIsolated {
                    self?.pitchDegrees = p
                    self?.rollDegrees = r
                    self?.yawDegrees = y
                    self?.quaternion = wxyz
                }
            }
        }
        if CMAltimeter.isRelativeAltitudeAvailable() {
            altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] data, _ in
                guard let data else { return }
                // CMAltitudeData.pressure is in kPa; multiply by 10 for hectopascals (hPa).
                let hpa = data.pressure.doubleValue * 10.0
                MainActor.assumeIsolated {
                    self?.barometricPressureHPa = hpa
                }
            }
        }
    }

    private func stop() {
        motion.stopDeviceMotionUpdates()
        altimeter.stopRelativeAltitudeUpdates()
        barometricPressureHPa = nil
        pitchDegrees = nil
        rollDegrees = nil
        yawDegrees = nil
        quaternion = nil
        referenceFrame = nil
    }

    /// Captures a synchronous sensor snapshot at shutter release.
    func snapshot(at date: Date, location: CaptureLocation?, heading: HeadingReading?) -> EnvironmentalContext {
        let trueHeading = heading?.trueHeading
        let magneticHeading = heading?.magneticHeading
        let solar = location.map { SunCalc.position(at: date, latitude: $0.latitude, longitude: $0.longitude) }
        // No uptime (it reveals the boot time, and Apple allows it on the device only) and no
        // relative altitude (its zero is just when the sensor started).
        return EnvironmentalContext(
            barometricPressureHPa: barometricPressureHPa,
            headingTrueDegrees: trueHeading,
            headingMagneticDegrees: magneticHeading,
            pitchDegrees: pitchDegrees,
            rollDegrees: rollDegrees,
            yawDegrees: yawDegrees,
            attitudeQuaternion: quaternion,
            attitudeReferenceFrame: quaternion == nil ? nil : referenceFrame,
            solarAltitudeDegrees: solar?.altitudeDegrees,
            solarAzimuthDegrees: solar?.azimuthDegrees
        )
    }
}
