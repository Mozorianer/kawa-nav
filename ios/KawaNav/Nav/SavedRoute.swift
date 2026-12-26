import CoreTransferable
import Foundation
import KawaNavCore
import MapKit
import UniformTypeIdentifiers

/// An imported route or a round trip, with its turns once they are known.
struct SavedRoute: Codable, Identifiable, Equatable {
    let id: String
    var name: String
    let created: Date
    var line: LineRoute
    /// The places a planned trip has to pass, for the map.
    var stops: [SavedPlace]?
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

/// A saved route as a GPX file, written when it is shared.
struct RouteFile: Transferable {
    let route: SavedRoute

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .gpx) { file in
            let name = file.route.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            let url = URL.temporaryDirectory.appending(path: name + ".gpx")
            try RideGpx.write(line: file.route.line.path, name: file.route.name).write(to: url, atomically: true, encoding: .utf8)
            return SentTransferredFile(url)
        }
    }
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
