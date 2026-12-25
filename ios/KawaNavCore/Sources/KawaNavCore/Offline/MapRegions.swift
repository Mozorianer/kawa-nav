import Foundation

/// The regions Geofabrik offers OpenStreetMap extracts of, out of its index (GeoJSON).
public struct MapRegion: Identifiable, Equatable {
    public let id: String
    public let name: String
    public let parent: String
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
    public static func list(_ index: Data) -> [MapRegion] {
        guard let root = try? JSONSerialization.jsonObject(with: index) as? [String: Any],
              let features = root["features"] as? [[String: Any]] else { return [] }
        var names: [String: String] = [:]
        for f in features {
            if let p = f["properties"] as? [String: Any], let id = p["id"] as? String { names[id] = p["name"] as? String }
        }
        return features.compactMap { f -> MapRegion? in
            guard let p = f["properties"] as? [String: Any], let id = p["id"] as? String, let name = p["name"] as? String,
                  let text = (p["urls"] as? [String: Any])?["pbf"] as? String, let url = URL(string: text), url.scheme == "https" else { return nil }
            var rings: [[Double]] = []
            collect((f["geometry"] as? [String: Any])?["coordinates"], &rings)
            let parent = (p["parent"] as? String).flatMap { names[$0] } ?? ""
            return MapRegion(id: id, name: name, parent: parent, url: url, rings: rings, area: rings.map(size).reduce(0, +))
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The smallest region that holds the place.
    public static func around(_ c: Coordinate, _ list: [MapRegion]) -> MapRegion? {
        list.filter { $0.contains(c) }.min { $0.area < $1.area }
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
