import CoreLocation
import CoreMotion
import Foundation
import JackdawCore
import Observation

/// Streams barometric pressure and 6-axis device attitude while environmental sensor
/// recording is turned on, so shutter release captures a fresh snapshot without waiting.
@MainActor @Observable
final class SensorProvider {
    private let motion = CMMotionManager()
    private let altimeter = CMAltimeter()
    private var active = false

    private(set) var barometricPressureHPa: Double?
    private(set) var relativeAltitudeMeters: Double?
    private(set) var pitchDegrees: Double?
    private(set) var rollDegrees: Double?
    private(set) var yawDegrees: Double?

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
            motion.startDeviceMotionUpdates(using: frame, to: .main) { [weak self] data, _ in
                guard let attitude = data?.attitude else { return }
                let deg = 180.0 / Double.pi
                let p = attitude.pitch * deg
                let r = attitude.roll * deg
                let y = attitude.yaw * deg
                MainActor.assumeIsolated {
                    self?.pitchDegrees = p
                    self?.rollDegrees = r
                    self?.yawDegrees = y
                }
            }
        }
        if CMAltimeter.isRelativeAltitudeAvailable() {
            altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] data, _ in
                guard let data else { return }
                // CMAltitudeData.pressure is in kPa; multiply by 10 for hectopascals (hPa).
                let hpa = data.pressure.doubleValue * 10.0
                let relAlt = data.relativeAltitude.doubleValue
                MainActor.assumeIsolated {
                    self?.barometricPressureHPa = hpa
                    self?.relativeAltitudeMeters = relAlt
                }
            }
        }
    }

    private func stop() {
        motion.stopDeviceMotionUpdates()
        altimeter.stopRelativeAltitudeUpdates()
        barometricPressureHPa = nil
        relativeAltitudeMeters = nil
        pitchDegrees = nil
        rollDegrees = nil
        yawDegrees = nil
    }

    /// Captures a synchronous sensor snapshot at shutter release.
    func snapshot(at date: Date, location: CaptureLocation?, heading: HeadingReading?) -> EnvironmentalContext {
        let trueHeading = heading?.trueHeading
        let magneticHeading = heading?.magneticHeading
        let solar = location.map { SunCalc.position(at: date, latitude: $0.latitude, longitude: $0.longitude) }
        return EnvironmentalContext(
            monotonicUptimeSeconds: ProcessInfo.processInfo.systemUptime,
            barometricPressureHPa: barometricPressureHPa,
            relativeAltitudeMeters: relativeAltitudeMeters,
            headingTrueDegrees: trueHeading,
            headingMagneticDegrees: magneticHeading,
            pitchDegrees: pitchDegrees,
            rollDegrees: rollDegrees,
            yawDegrees: yawDegrees,
            solarAltitudeDegrees: solar?.altitudeDegrees,
            solarAzimuthDegrees: solar?.azimuthDegrees
        )
    }
}
