import Foundation
import KawaNavCore
import MapKit
import UniformTypeIdentifiers

/// An imported route, with its turns once they are known.
struct SavedRoute: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let created: Date
    var line: LineRoute
}

/// The route as the screens draw it, from Apple Maps or from a file.
struct ShownRoute {
    let polyline: MKPolyline
    let distance: Double
    let expectedTravelTime: TimeInterval

    init(_ route: MKRoute) {
        polyline = route.polyline
        distance = route.distance
        expectedTravelTime = route.expectedTravelTime
    }

    init(_ path: [Coordinate], distance: Double, time: TimeInterval) {
        let points = path.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        polyline = MKPolyline(coordinates: points, count: points.count)
        self.distance = distance
        expectedTravelTime = time
    }

    private init(polyline: MKPolyline, distance: Double, time: TimeInterval) {
        self.polyline = polyline
        self.distance = distance
        expectedTravelTime = time
    }

    func taking(_ time: TimeInterval) -> ShownRoute { ShownRoute(polyline: polyline, distance: distance, time: time) }
}

/// The imported routes, on the phone only: a file each.
struct SavedRoutes {
    private let folder = URL.applicationSupportDirectory.appending(path: "Routes", directoryHint: .isDirectory)

    init() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var f = folder
        try? f.setResourceValues(values)
    }

    private func file(_ id: String) -> URL { folder.appending(path: id + ".json") }

    func list() -> [SavedRoute] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .compactMap { try? JSONDecoder().decode(SavedRoute.self, from: Data(contentsOf: $0)) }
            .sorted { $0.created > $1.created }
    }

    func save(_ route: SavedRoute) { try? JSONEncoder().encode(route).write(to: file(route.id), options: .atomic) }
    func delete(_ route: SavedRoute) { try? FileManager.default.removeItem(at: file(route.id)) }
}

extension UTType {
    static let gpx = UTType(importedAs: "com.topografix.gpx", conformingTo: .xml)
}

extension Maneuver {
    /// The service's sentence, or a plain word for a bend it did not name.
    var text: String {
        if !instruction.isEmpty { return instruction }
        switch turn {
        case 1, 5: return String(localized: "Turn left")
        case 2, 6: return String(localized: "Turn right")
        case 3: return String(localized: "Sharp left")
        case 4: return String(localized: "Sharp right")
        case 7, 8: return String(localized: "Turn round")
        default: return ""
        }
    }
}
