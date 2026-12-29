import CoreLocation
import UIKit

/// A posição simulada some quando a conexão fecha, então o app precisa seguir vivo
/// em segundo plano. O modo "location" garante isso e ainda mostra o que o iOS
/// está informando para os outros apps.
@MainActor
final class KeepAlive: NSObject, ObservableObject, CLLocationManagerDelegate {
    /// Última posição que o sistema entregou.
    @Published private(set) var reported: CLLocation?
    @Published private(set) var denied = false

    private let manager = CLLocationManager()
    private var session: CLBackgroundActivitySession?
    private var holders = 0

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.pausesLocationUpdatesAutomatically = false
        denied = [.denied, .restricted].contains(manager.authorizationStatus)
    }

    func start() {
        holders += 1
        guard holders == 1 else { return }
        manager.requestWhenInUseAuthorization()
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        session = CLBackgroundActivitySession()
        manager.startUpdatingLocation()
    }

    func stop() {
        holders = max(0, holders - 1)
        guard holders == 0 else { return }
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        session?.invalidate()
        session = nil
        reported = nil
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated { reported = locations.last }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            denied = [.denied, .restricted].contains(self.manager.authorizationStatus)
            if holders > 0, !denied { self.manager.startUpdatingLocation() }
        }
    }
}
