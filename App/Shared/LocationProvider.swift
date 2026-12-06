import CoreLocation
import MoriartyKit

/// Keeps a recent location fix while location recording is on, so the shutter never
/// waits for GPS. Runs only while the setting is enabled.
@MainActor
final class LocationProvider: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private(set) var latest: CLLocation?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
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

    /// The latest fix if it is less than two minutes old.
    var current: CaptureLocation? {
        guard let latest, latest.timestamp.timeIntervalSinceNow > -120, latest.horizontalAccuracy >= 0 else { return nil }
        return CaptureLocation(
            latitude: latest.coordinate.latitude,
            longitude: latest.coordinate.longitude,
            horizontalAccuracy: latest.horizontalAccuracy,
            altitude: latest.verticalAccuracy >= 0 ? latest.altitude : nil,
            timestamp: latest.timestamp
        )
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        Task { @MainActor in self.latest = last }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
