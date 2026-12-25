import Foundation

/// The regions Geofabrik offers OpenStreetMap extracts of, out of its index (GeoJSON).
public struct MapRegion: Identifiable, Equatable {
    public let id: String
    public let name: String
    /// The country's or the continent's name.
    public let parent: String
    /// The id of the region this one is a part of, nil for a continent.
    public let parentId: String?
    /// ISO 3166-1, "DE", for a country.
    public let country: String?
    /// The download, about; nil when it is not known.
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

    /// Sorted by name; empty when the data is no index.
    /// `sizes`: megabytes of each download by id, which the index does not tell.
    public static func list(_ index: Data, sizes: [String: Int] = [:]) -> [MapRegion] {
        guard let root = try? JSONSerialization.jsonObject(with: index) as? [String: Any],
              let features = root["features"] as? [[String: Any]] else { return [] }
        var names: [String: String] = [:]
        for f in features {
            if let p = f["properties"] as? [String: Any], let id = p["id"] as? String { names[id] = (p["name"] as? String).map(clean) }
        }
        return features.compactMap { f -> MapRegion? in
            guard let p = f["properties"] as? [String: Any], let id = p["id"] as? String, let name = p["name"] as? String,
                  let text = (p["urls"] as? [String: Any])?["pbf"] as? String, let url = URL(string: text), url.scheme == "https" else { return nil }
            var rings: [[Double]] = []
            collect((f["geometry"] as? [String: Any])?["coordinates"], &rings)
            let parent = (p["parent"] as? String).flatMap { names[$0] } ?? ""
            let codes = p["iso3166-1:alpha2"] as? [String] ?? []
            return MapRegion(id: id, name: clean(name), parent: parent, parentId: p["parent"] as? String,
                             country: codes.count == 1 ? codes[0] : nil, megabytes: sizes[id], url: url, rings: rings, area: rings.map(size).reduce(0, +))
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// "Vestlandet<br />(Western Norway)": the part before the break.
    private static func clean(_ name: String) -> String {
        name.components(separatedBy: "<br")[0].trimmingCharacters(in: .whitespaces)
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

    private static func collect(_ any: Any?, _ out: inout [[Double]]) {
        guard let list = any as? [Any], let first = list.first as? [Any] else { return }
        if first.first is NSNumber {
            let ring = list.compactMap { $0 as? [Any] }.flatMap { p in p.prefix(2).compactMap { ($0 as? NSNumber)?.doubleValue } }
            if ring.count >= 6 { out.append(ring) }
        } else {
            for l in list { collect(l, &out) }
        }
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
