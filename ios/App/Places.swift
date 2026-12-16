import Foundation
import CoreLocation

struct Place: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var subtitle: String
    var lat: Double
    var lon: Double

    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }

    init(name: String, subtitle: String = "", coordinate c: CLLocationCoordinate2D) {
        self.name = name; self.subtitle = subtitle; lat = c.latitude; lon = c.longitude
    }

    func same(_ c: CLLocationCoordinate2D) -> Bool { abs(lat - c.latitude) < 1e-5 && abs(lon - c.longitude) < 1e-5 }
}

/// Saved and recent places, plus small preferences.
final class Places: ObservableObject {
    @Published var favorites: [Place] = [] { didSet { save("favorites", favorites) } }
    @Published var recents: [Place] = [] { didSet { save("recents", recents) } }
    @Published var miles: Bool = UserDefaults.standard.bool(forKey: "miles") {
        didSet { UserDefaults.standard.set(miles, forKey: "miles") }
    }
    @Published var haptics: Bool = UserDefaults.standard.object(forKey: "haptics") as? Bool ?? true {
        didSet { UserDefaults.standard.set(haptics, forKey: "haptics") }
    }

    init() {
        favorites = load("favorites")
        recents = load("recents")
    }

    func isFavorite(_ c: CLLocationCoordinate2D) -> Bool { favorites.contains { $0.same(c) } }

    func toggleFavorite(_ p: Place) {
        if let i = favorites.firstIndex(where: { $0.same(p.coordinate) }) { favorites.remove(at: i) }
        else { favorites.insert(p, at: 0) }
    }

    func used(_ p: Place) {
        recents.removeAll { $0.same(p.coordinate) }
        recents.insert(p, at: 0)
        if recents.count > 12 { recents = Array(recents.prefix(12)) }
    }

    func distance(_ meters: Double) -> String {
        if miles {
            let mi = meters / 1609.34
            return mi < 0.1 ? String(format: "%.0f ft", meters * 3.281) : String(format: mi < 10 ? "%.1f mi" : "%.0f mi", mi)
        }
        return meters < 1000 ? String(format: "%.0f m", meters) : String(format: meters < 10000 ? "%.1f km" : "%.0f km", meters / 1000)
    }

    func speed(_ kmh: Double) -> String {
        miles ? String(format: "%.0f mph", kmh / 1.609) : String(format: "%.0f km/h", kmh)
    }

    private func save(_ key: String, _ v: [Place]) {
        if let d = try? JSONEncoder().encode(v) { UserDefaults.standard.set(d, forKey: key) }
    }

    private func load(_ key: String) -> [Place] {
        guard let d = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Place].self, from: d)) ?? []
    }
}

func duration(_ seconds: Int) -> String {
    if seconds < 60 { return "\(seconds) s" }
    let m = seconds / 60
    if m < 60 { return "\(m) min" }
    return "\(m / 60) h \(m % 60) min"
}
