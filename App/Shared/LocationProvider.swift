import CoreLocation
import JackdawKit
import Observation

/// Sendable compass heading snapshot extracted from `CLHeading`.
struct HeadingReading: Sendable, Equatable {
    let trueHeading: Double?
    let magneticHeading: Double?

    var bestHeading: Double? { trueHeading ?? magneticHeading }
}

/// Keeps a recent location fix while location recording is on, so the shutter never
/// waits for GPS. Optionally supplies compass heading when environmental sensors are on.
@MainActor @Observable
final class LocationProvider: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private(set) var latest: CLLocation?
    private(set) var latestHeading: HeadingReading?
    /// False when location access is denied or restricted for the app.
    private(set) var allowed = true

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        allowed = Self.allowed(manager.authorizationStatus)
    }

    private nonisolated static func allowed(_ status: CLAuthorizationStatus) -> Bool {
        status != .denied && status != .restricted
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let allowed = Self.allowed(manager.authorizationStatus)
        Task { @MainActor in self.allowed = allowed }
    }

    func setEnabled(_ enabled: Bool) {
        if enabled {
            if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
            manager.startUpdatingLocation()
        } else {
            manager.stopUpdatingLocation()
            latest = nil
        }
    }

    func setHeadingEnabled(_ enabled: Bool) {
        guard CLLocationManager.headingAvailable() else { return }
        if enabled {
            manager.headingFilter = 1
            manager.startUpdatingHeading()
        } else {
            manager.stopUpdatingHeading()
            latestHeading = nil
        }
    }

    /// The latest fix if it is less than two minutes old.
    var current: CaptureLocation? {
        guard let latest, latest.timestamp.timeIntervalSinceNow > -120, latest.horizontalAccuracy >= 0 else { return nil }
        return CaptureLocation(
            latitude: latest.coordinate.latitude,
            longitude: latest.coordinate.longitude,
            horizontalAccuracy: latest.horizontalAccuracy,
            altitude: latest.verticalAccuracy >= 0 ? latest.altitude : nil,
            verticalAccuracy: latest.verticalAccuracy >= 0 ? latest.verticalAccuracy : nil,
            speed: latest.speed >= 0 ? latest.speed : nil,
            course: latest.course >= 0 ? latest.course : nil,
            timestamp: latest.timestamp
        )
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        Task { @MainActor in self.latest = last }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        guard newHeading.headingAccuracy >= 0 else { return }
        let reading = HeadingReading(
            trueHeading: newHeading.trueHeading >= 0 ? newHeading.trueHeading : nil,
            magneticHeading: newHeading.magneticHeading >= 0 ? newHeading.magneticHeading : nil
        )
        Task { @MainActor in self.latestHeading = reading }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
