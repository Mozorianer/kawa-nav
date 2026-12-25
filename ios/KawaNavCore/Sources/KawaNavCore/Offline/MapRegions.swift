import Foundation

/// The regions Geofabrik offers OpenStreetMap extracts of, as `ios/scripts/map-regions.py` writes them
/// from its index for the app.
public struct MapRegion: Identifiable, Equatable {
    public let id: String
    public let name: String
    /// The country's or the continent's name.
    public let parent: String
    /// The id of the region this one is a part of, nil for a continent.
    public let parentId: String?
    /// ISO 3166-1, "DE", for a country.
    public let country: String?
    /// The download, about; nil when it was not known.
    public let megabytes: Int?
    public let url: URL
    /// lon, lat pairs; inside is by the even-odd rule.
    let rings: [[Double]]
    let area: Double

    public func contains(_ c: Coordinate) -> Bool {
        var inside = false
        for r in rings {
            let n = r.count / 2
            var j = n - 1
            for i in 0..<n {
                let xi = r[2 * i], yi = r[2 * i + 1], xj = r[2 * j], yj = r[2 * j + 1]
                if (yi > c.latitude) != (yj > c.latitude), c.longitude < (xj - xi) * (c.latitude - yi) / (yj - yi) + xi { inside.toggle() }
                j = i
            }
        }
        return inside
    }

    /// One region of the app's list, `MapRegions.json`.
    private struct Entry: Decodable {
        let id, name: String
        let parent, country: String?
        let pbf: URL
        let megabytes: Int?
        let rings: [[Double]]
    }

    /// Sorted by name; empty when the data is no such list.
    public static func list(_ data: Data) -> [MapRegion] {
        guard let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        let names = Dictionary(entries.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        return entries.filter { $0.pbf.scheme == "https" }.map { e in
            MapRegion(id: e.id, name: e.name, parent: e.parent.flatMap { names[$0] } ?? "", parentId: e.parent, country: e.country,
                      megabytes: e.megabytes, url: e.pbf, rings: e.rings, area: e.rings.map(size).reduce(0, +))
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The smallest region that holds the place.
    public static func around(_ c: Coordinate, _ list: [MapRegion]) -> MapRegion? {
        list.filter { $0.contains(c) }.min { $0.area < $1.area }
    }

    /// Whether the other region lies in this one, as Berlin does in "Brandenburg (mit Berlin)".
    func covers(_ other: MapRegion) -> Bool {
        guard area > other.area, let ring = other.rings.max(by: { $0.count < $1.count }) else { return false }
        let n = ring.count / 2, step = max(1, n / 40)
        let points = stride(from: 0, to: n, by: step).map { Coordinate(latitude: ring[2 * $0 + 1], longitude: ring[2 * $0]) }
        return points.filter(contains).count * 10 >= points.count * 9
    }

    private static func size(_ r: [Double]) -> Double {
        var a = 0.0, j = r.count / 2 - 1
        for i in 0..<(r.count / 2) {
            a += (r[2 * j] - r[2 * i]) * (r[2 * j + 1] + r[2 * i + 1])
            j = i
        }
        return abs(a) / 2
    }
}
