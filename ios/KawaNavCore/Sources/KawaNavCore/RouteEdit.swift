import Foundation

/// A route being changed: the line and the points on it that can be moved or taken out. The roads between
/// two points come from the directions service (`stops` says what to ask), the rest of the line stays.
public struct RouteEdit: Equatable {
    /// A point about every this many metres, to begin with.
    static let everyM = 8000.0

    public private(set) var line: LineRoute
    /// Metres of the points along the line, without its two ends.
    public private(set) var marks: [Double]

    public init(_ line: LineRoute) {
        self.line = line
        let length = line.length
        let n = max(2, min(24, Int((length / RouteEdit.everyM).rounded())))
        marks = length < 1000 ? [] : (1...n).map { length * Double($0) / Double(n + 1) }
    }

    public var points: [Coordinate] {
        let ruler = Ruler(line.path)
        return marks.map(ruler.point)
    }

    /// From the point before to the point after.
    private func around(_ i: Int) -> (from: Double, to: Double) {
        (i > 0 ? marks[i - 1] : 0, i + 1 < marks.count ? marks[i + 1] : line.length)
    }

    // MARK: what to ask the service for

    /// The way without the point, or with it at another place.
    public func stops(without i: Int) -> [Coordinate] {
        let piece = around(i)
        return [line.point(at: piece.from), line.point(at: piece.to)]
    }

    public func stops(moving i: Int, to place: Coordinate) -> [Coordinate] {
        let ends = stops(without: i)
        return [ends[0], place, ends[1]]
    }

    public func stops(through place: Coordinate) -> [Coordinate] {
        let piece = line.detour(through: place)
        return [line.point(at: piece.from), place, line.point(at: piece.to)]
    }

    // MARK: the changes, with the service's ways between those stops

    public func without(_ i: Int, _ ways: [RoundTrip.Way]) -> RouteEdit {
        replacing(around(i), ways, dropping: i, adding: nil)
    }

    public func moving(_ i: Int, to place: Coordinate, _ ways: [RoundTrip.Way]) -> RouteEdit {
        replacing(around(i), ways, dropping: i, adding: place)
    }

    public func leading(through place: Coordinate, _ ways: [RoundTrip.Way]) -> RouteEdit {
        replacing(line.detour(through: place), ways, dropping: nil, adding: place)
    }

    /// Without a piece that goes out and back.
    public func cutting(_ spur: LineRoute.Spur) -> RouteEdit {
        replacing((spur.from, spur.to), [], dropping: nil, adding: nil)
    }

    public var reversed: RouteEdit {
        var e = self
        e.line = line.reversed
        let length = e.line.length
        e.marks = marks.reversed().map { length - $0 }
        return e
    }

    private func replacing(_ piece: (from: Double, to: Double), _ ways: [RoundTrip.Way], dropping: Int?, adding: Coordinate?) -> RouteEdit {
        var e = self
        e.line = line.replacing(from: piece.from, to: piece.to, with: ways)
        let shift = e.line.length - line.length
        let kept = marks.enumerated().filter { $0.offset != dropping }.map(\.element)
        e.marks = kept.filter { $0 <= piece.from + 1 }
        if let adding {
            let end = piece.to + shift
            let hit = Ruler(e.line.path).nearest(adding, from: piece.from, to: end)
            e.marks.append(min(end, max(piece.from, hit.along)))
        }
        e.marks += kept.filter { $0 >= piece.to - 1 }.map { $0 + shift }
        return e
    }
}

extension LineRoute {
    /// A piece that leaves the way and comes back to the same place on the same road.
    public struct Spur: Equatable {
        public let from: Double
        public let to: Double
        public var length: Double { to - from }
    }

    /// The out-and-back pieces of the line, from 150 m up. A loop that ends where it began is none, nor are
    /// the bends of a pass road, whose arms do not lie on each other.
    public func spurs() -> [Spur] {
        let step = 10.0, ruler = Ruler(path)
        let pts = ruler.each(step)
        guard pts.count > 30 else { return [] }
        let mLat = 111_195.0, mLon = mLat * cos(pts[0].latitude * .pi / 180)
        let xy = pts.map { (x: ($0.longitude - pts[0].longitude) * mLon, y: ($0.latitude - pts[0].latitude) * mLat) }
        func near(_ a: Int, _ b: Int) -> Bool {
            let dx = xy[a].x - xy[b].x, dy = xy[a].y - xy[b].y
            return dx * dx + dy * dy < 14 * 14
        }
        struct Cell: Hashable { let x: Int, y: Int }
        func cell(_ i: Int) -> Cell { Cell(x: Int((xy[i].x / 20).rounded(.down)), y: Int((xy[i].y / 20).rounded(.down))) }
        var grid: [Cell: [Int]] = [:]
        for i in pts.indices { grid[cell(i), default: []].append(i) }
        // the whole of a round trip is no spur
        let longest = Int(min(15_000, ruler.length * 0.3) / step)

        /// How many steps the way out lies on the way back, from the base inwards.
        func retraced(_ i: Int, _ j: Int) -> Int {
            var k = 0, misses = 0
            while i + k < j - k {
                // the two are not sampled at the same places: one step either way is the same
                if near(i + k, j - k) || near(i + k, j - k - 1) || near(i + k, j - k + 1 < pts.count ? j - k + 1 : j - k) {
                    misses = 0
                } else {
                    misses += 1
                    if misses > 3 { return k - 3 }
                }
                k += 1
            }
            return k
        }

        var out: [Spur] = []
        var i = 0
        while i < pts.count - 15 {
            let c = cell(i)
            var last = -1
            for x in -1...1 {
                for y in -1...1 {
                    for j in grid[Cell(x: c.x + x, y: c.y + y)] ?? [] where j >= i + 15 && j <= i + longest && j > last && near(i, j) {
                        // most of it on the same road: a small loop to turn round at its end is allowed
                        if Double(2 * retraced(i, j)) >= 0.6 * Double(j - i) { last = j }
                    }
                }
            }
            if last > 0 {
                out.append(Spur(from: Double(i) * step, to: min(ruler.length, Double(last) * step)))
                i = last
            } else {
                i += 1
            }
        }
        return out
    }

    /// The line without them.
    public func withoutSpurs() -> LineRoute {
        spurs().reversed().reduce(self) { $0.replacing(from: $1.from, to: $1.to, with: []) }
    }
}
