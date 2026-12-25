import Foundation

/// Which parts of a line are not paved, after OpenStreetMap: Apple's directions say nothing about it.
public enum Surface {
    static let unpaved = "unpaved|gravel|fine_gravel|compacted|pebblestone|ground|dirt|earth|grass|mud|sand|rock|woodchips"
    /// The line and the map's road are the same this close.
    static let sameM = 9.0
    /// Shorter pieces are left out: a track that crosses, two maps that differ a little.
    static let shortest = 60.0

    public struct Stretch: Equatable {
        public let from: Double
        public let to: Double
        public var length: Double { to - from }
    }

    /// The question for an Overpass server: the unpaved roads along the line. Nothing but the line is in it.
    public static func query(_ line: LineRoute) -> String {
        let points = LineRoute.simplify(line.path, within: 6)
            .map { String(format: "%.5f,%.5f", $0.latitude, $0.longitude) }.joined(separator: ",")
        return """
        [out:json][timeout:25];
        (way(around:16,\(points))[highway][surface~"^(\(unpaved))$"];
        way(around:16,\(points))[highway=track][!surface][tracktype!=grade1];);
        out tags geom qt;
        """
    }

    /// The server's roads out of its answer; nil when it is none.
    public static func roads(in answer: Data) -> [[Coordinate]]? {
        struct Answer: Decodable {
            struct Element: Decodable { let geometry: [Point?]? }
            struct Point: Decodable { let lat: Double, lon: Double }
            let elements: [Element]
            let remark: String?
        }
        guard let a = try? JSONDecoder().decode(Answer.self, from: answer), a.remark == nil else { return nil }
        return a.elements.map { ($0.geometry ?? []).compactMap { $0 }.map { Coordinate(latitude: $0.lat, longitude: $0.lon) } }
    }

    /// The parts of the line that run on one of these roads.
    public static func stretches(of line: LineRoute, on roads: [[Coordinate]]) -> [Stretch] {
        guard let origin = line.path.first, !roads.isEmpty else { return [] }
        let mLat = 111_195.0, mLon = mLat * cos(origin.latitude * .pi / 180)
        func flat(_ c: Coordinate) -> (x: Double, y: Double) {
            ((c.longitude - origin.longitude) * mLon, (c.latitude - origin.latitude) * mLat)
        }
        struct Cell: Hashable { let x: Int, y: Int }
        struct Piece { let ax: Double, ay: Double, bx: Double, by: Double }
        let size = 50.0
        func cell(_ x: Double, _ y: Double) -> Cell { Cell(x: Int((x / size).rounded(.down)), y: Int((y / size).rounded(.down))) }
        var grid: [Cell: [Piece]] = [:]
        for road in roads where road.count > 1 {
            let p = road.map(flat)
            for i in 1..<p.count {
                let length = hypot(p[i].x - p[i - 1].x, p[i].y - p[i - 1].y), n = max(1, Int((length / 40).rounded(.up)))
                for k in 0..<n {
                    let f = Double(k) / Double(n), g = Double(k + 1) / Double(n)
                    let q = Piece(ax: p[i - 1].x + (p[i].x - p[i - 1].x) * f, ay: p[i - 1].y + (p[i].y - p[i - 1].y) * f,
                                  bx: p[i - 1].x + (p[i].x - p[i - 1].x) * g, by: p[i - 1].y + (p[i].y - p[i - 1].y) * g)
                    grid[cell((q.ax + q.bx) / 2, (q.ay + q.by) / 2), default: []].append(q)
                }
            }
        }
        let step = 20.0, ruler = Ruler(line.path), pts = ruler.each(step).map(flat)
        func on(_ i: Int) -> Bool {
            let a = pts[max(0, i - 1)], b = pts[min(pts.count - 1, i + 1)], p = pts[i], c = cell(p.x, p.y)
            let run = hypot(b.x - a.x, b.y - a.y)
            guard run > 1 else { return false }
            for x in -1...1 {
                for y in -1...1 {
                    for q in grid[Cell(x: c.x + x, y: c.y + y)] ?? [] {
                        let dx = q.bx - q.ax, dy = q.by - q.ay, len = hypot(dx, dy)
                        guard len > 0.1 else { continue }
                        let t = max(0, min(1, ((p.x - q.ax) * dx + (p.y - q.ay) * dy) / (len * len)))
                        guard hypot(q.ax + t * dx - p.x, q.ay + t * dy - p.y) <= sameM else { continue }
                        // along it, not across: within 30 degrees
                        if abs((dx * (b.x - a.x) + dy * (b.y - a.y)) / (len * run)) > 0.87 { return true }
                    }
                }
            }
            return false
        }
        var out: [Stretch] = [], from: Double?, last = 0.0
        for i in pts.indices {
            let at = min(ruler.length, Double(i) * step)
            if on(i) {
                if from == nil { from = at }
                last = at
            } else if let f = from, at - last > 60 { // a gap of three samples ends it
                if last - f >= shortest { out.append(Stretch(from: f, to: last)) }
                from = nil
            }
        }
        if let f = from, last - f >= shortest { out.append(Stretch(from: f, to: last)) }
        return out
    }
}

extension LineRoute {
    public func piece(from: Double, to: Double) -> [Coordinate] { Ruler(path).slice(from, to) }
}
