import CoreLocation
import MapKit

struct Place: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var detail: String
    var latitude: Double
    var longitude: Double

    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }

    var coordinateText: String { String(format: "%.5f, %.5f", latitude, longitude) }

    func isSamePoint(as other: Place?) -> Bool {
        guard let other else { return false }
        return abs(latitude - other.latitude) < 0.00001 && abs(longitude - other.longitude) < 0.00001
    }
}

/// Lugares salvos e recentes.
@MainActor
final class PlaceBook: ObservableObject {
    @Published private(set) var saved: [Place] { didSet { store(saved, "salvos") } }
    @Published private(set) var recent: [Place] { didSet { store(recent, "recentes") } }

    init() {
        saved = Self.read("salvos")
        recent = Self.read("recentes")
    }

    func isSaved(_ place: Place) -> Bool { saved.contains { $0.isSamePoint(as: place) } }

    func toggle(_ place: Place) {
        if isSaved(place) {
            saved.removeAll { $0.isSamePoint(as: place) }
        } else {
            saved.insert(place, at: 0)
        }
    }

    func visit(_ place: Place) {
        recent = Array(([place] + recent.filter { !$0.isSamePoint(as: place) }).prefix(12))
    }

    func clearRecent() { recent = [] }

    private func store(_ list: [Place], _ key: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: key)
    }

    private static func read(_ key: String) -> [Place] {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([Place].self, from: $0) } ?? []
    }
}

/// Busca do mapa. Também aceita coordenadas digitadas.
@MainActor
final class PlaceSearch: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published var text = "" { didSet { update() } }
    @Published private(set) var results: [MKLocalSearchCompletion] = []

    private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
        // Sem isto a busca favorece o que está perto.
        completer.region = MKCoordinateRegion(.world)
    }

    /// Aceita "-33.44890, -70.66930".
    var typedCoordinate: Place? {
        let parts = text.split(whereSeparator: { ",; ".contains($0) }).compactMap { Double($0) }
        guard parts.count == 2, abs(parts[0]) <= 90, abs(parts[1]) <= 180 else { return nil }
        return Place(name: "Ponto no mapa", detail: "", latitude: parts[0], longitude: parts[1])
    }

    private func update() {
        let query = text.trimmingCharacters(in: .whitespaces)
        if query.isEmpty || typedCoordinate != nil {
            completer.cancel()
            results = []
        } else {
            completer.queryFragment = query
        }
    }

    func resolve(_ completion: MKLocalSearchCompletion) async -> Place? {
        let request = MKLocalSearch.Request(completion: completion)
        guard let item = try? await MKLocalSearch(request: request).start().mapItems.first else { return nil }
        let point = item.placemark.coordinate
        return Place(name: completion.title, detail: completion.subtitle, latitude: point.latitude, longitude: point.longitude)
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        MainActor.assumeIsolated { results = self.completer.results }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {}
}

enum PlaceNamer {
    private static let geocoder = CLGeocoder()

    static func describe(_ coordinate: CLLocationCoordinate2D) async -> (name: String, detail: String)? {
        geocoder.cancelGeocode()
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        guard let mark = try? await geocoder.reverseGeocodeLocation(location).first else { return nil }
        if let water = mark.ocean ?? mark.inlandWater { return (water, mark.country ?? "") }
        let street = [mark.thoroughfare, mark.subThoroughfare].compactMap { $0 }.joined(separator: ", ")
        let candidates = [street, mark.subLocality, mark.locality, mark.administrativeArea, mark.country]
            .compactMap { $0 }.filter { !$0.isEmpty }
        guard let name = candidates.first else { return nil }
        var seen: Set<String> = [name]
        let detail = [mark.locality, mark.administrativeArea, mark.country]
            .compactMap { $0 }.filter { seen.insert($0).inserted }.joined(separator: ", ")
        return (name, detail)
    }
}
