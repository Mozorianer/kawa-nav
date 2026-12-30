import Foundation

/// What waits on a line: bends, hazards, its surface, speed limits and petrol stations. The bends come from the
/// line itself, all else from the offline map where it holds the line's roads.
public struct RoadReport: Equatable {

    public struct Spot: Equatable {
        public let kind: Hazard.Kind
        /// Metres along the line; the same for a single place.
        public let from: Double
        public let to: Double
        public var length: Double { to - from }
    }

    public struct Fuel: Equatable {
        public let at: Double
        /// Metres beside the line.
        public let off: Double
        public let name: String
        public let position: Coordinate
    }

    public struct Limit: Equatable {
        public let from: Double
        /// km/h, 0 for unknown.
        public let kmh: Int
    }

    public private(set) var bends: [Bend] = []
    public private(set) var spots: [Spot] = []
    public private(set) var fuel: [Fuel] = []
    public private(set) var limits: [Limit] = []
    /// The share of the line that is on roads of the map, 0...1.
    public private(set) var known = 0.0

    /// The line it is about.
    public let path: [Coordinate]

    /// Petrol stations this close to the line count.
    static let fuelM = 400.0
    static let step = 20.0

    /// `turns`: metres of the maneuvers; a corner there is a turn, no bend.
    public init(_ path: [Coordinate], turns: [Double] = [], graph: RouteGraph? = nil) {
        self.path = path
        bends = CurveDetector.bends(path).filter { b in !turns.contains { $0 > b.from - 25 && $0 < b.to + 25 } }
        guard let graph, !graph.isEmpty, path.count > 1 else { return }
        let ruler = Ruler(path), pts = ruler.each(RoadReport.step)
        guard pts.count > 2 else { return }
        func at(_ i: Int) -> Double { min(ruler.length, Double(i) * RoadReport.step) }

        // the road at each sample
        var flags: [RouteGraph.Flags?] = []
        for i in pts.indices {
            if i % 512 == 0 && Task.isCancelled { return }
            let a = pts[max(0, i - 1)], b = pts[min(pts.count - 1, i + 1)]
            flags.append(graph.road(at: pts[i], course: Geo.bearing(a, b), within: 15).map { graph.flags($0.edge) })
        }
        known = Double(flags.filter { $0 != nil }.count) / Double(flags.count)

        var found: [Spot] = []
        func stretches(_ kind: Hazard.Kind, atLeast: Double, _ on: (RouteGraph.Flags) -> Bool) {
            var from: Double?, last = 0.0
            func end() {
                if let f = from, last - f >= atLeast { found.append(Spot(kind: kind, from: f, to: last)) }
                from = nil
            }
            for i in flags.indices {
                if flags[i].map(on) == true {
                    if from == nil { from = at(i) }
                    last = at(i)
                } else if from != nil, at(i) - last > 60 { end() }
            }
            end()
        }
        stretches(.unpaved, atLeast: 40) { $0.surface == 2 }
        stretches(.badRoad, atLeast: 40) { $0.surface == 3 }
        stretches(.cobbles, atLeast: 40) { $0.hasCobbles && $0.surface < 2 }
        for kind in [Hazard.Kind.animals, .rocks, .slippery, .ford] {
            stretches(kind, atLeast: 0) { $0.hazard == kind.rawValue }
        }
        for (i, f) in flags.enumerated() {
            let kmh = f?.maxspeed ?? 0
            // a side road at a junction is no new limit
            if limits.last?.kmh != kmh, i + 2 >= flags.count || (flags[i + 1]?.maxspeed ?? 0) == kmh { limits.append(Limit(from: at(i), kmh: kmh)) }
        }

        // the places near the line, by squares
        struct Cell: Hashable { let x: Int32, y: Int32 }
        let lat0 = pts[0].latitude, mLat = 111_195.0, size = RoadReport.fuelM
        func flat(_ c: Coordinate) -> (x: Double, y: Double) { (c.longitude * mLat * cos(lat0 * .pi / 180), c.latitude * mLat) }
        func cell(_ p: (x: Double, y: Double)) -> Cell { Cell(x: Int32((p.x / size).rounded(.down)), y: Int32((p.y / size).rounded(.down))) }
        let xy = pts.map(flat)
        var grid: [Cell: [Int]] = [:]
        for (i, p) in xy.enumerated() { grid[cell(p), default: []].append(i) }
        graph.eachPlace { kind, position, name in
            let p = flat(position), c = cell(p)
            let reach = kind == Hazard.fuel ? RoadReport.fuelM : 30
            var near: [(i: Int, d: Double)] = []
            for x in -1...1 {
                for y in -1...1 {
                    for i in grid[Cell(x: c.x + Int32(x), y: c.y + Int32(y))] ?? [] {
                        let d = hypot(xy[i].x - p.x, xy[i].y - p.y)
                        if d <= reach { near.append((i, d)) }
                    }
                }
            }
            near.sort { $0.i < $1.i }
            // each time the line comes by
            var passes: [[(i: Int, d: Double)]] = []
            for n in near { if let l = passes.last?.last, n.i - l.i <= 50 { passes[passes.count - 1].append(n) } else { passes.append([n]) } }
            for pass in passes {
                guard let best = pass.min(by: { $0.d < $1.d }) else { continue }
                if kind == Hazard.fuel {
                    fuel.append(Fuel(at: at(best.i), off: best.d, name: name(), position: position))
                    continue
                }
                let hit = ruler.nearest(position, from: max(0, at(best.i) - 40), to: at(best.i) + 40)
                guard hit.off <= 9, let k = Hazard.Kind(rawValue: kind) else { continue }
                // a line drawn a little beside its road still has it, a side street's own is not on the way; signs
                // stand beside the road
                if hit.off > 3, [.bump, .cattleGrid, .levelCrossing, .ford].contains(k) {
                    let here = graph.road(at: ruler.point(hit.along), course: Geo.bearing(ruler.point(hit.along - 10), ruler.point(hit.along + 10)), within: 15)
                    guard let on = graph.nearest(position, within: 5, { _, _ in true }), on.edge == here?.edge else { continue }
                }
                found.append(Spot(kind: k, from: hit.along, to: hit.along))
            }
        }
        fuel.sort { $0.at < $1.at }

        // several signs or bumps in a row are one
        found.sort { $0.from < $1.from }
        for s in found {
            let gap = s.kind == .animals || s.kind == .rocks ? 1500.0 : s.kind == .bump ? 250 : 80
            if let i = spots.lastIndex(where: { $0.kind == s.kind }), s.from - spots[i].to <= gap {
                spots[i] = Spot(kind: s.kind, from: spots[i].from, to: max(spots[i].to, s.to))
            } else {
                spots.append(s)
            }
        }
    }

    public var length: Double { Ruler(path).length }

    /// The place at so many metres, and the line between two.
    public func points(of spots: [Spot]) -> [(spot: Spot, path: [Coordinate])] {
        let r = Ruler(path)
        return spots.map { ($0, $0.length > 0 ? r.slice($0.from, $0.to) : [r.point($0.from)]) }
    }

    public func points(of bends: [Bend]) -> [(bend: Bend, at: Coordinate)] {
        let r = Ruler(path)
        return bends.map { ($0, r.point(($0.from + $0.to) / 2)) }
    }

    public func point(at metres: Double) -> Coordinate { Ruler(path).point(metres) }

    /// Metres that are not paved.
    public var unpaved: [Spot] { spots.filter { $0.kind == .unpaved || $0.kind == .badRoad } }

    /// The speed limit at so many metres, nil when it is not known.
    public func limit(at metres: Double) -> Int? {
        limits.last { $0.from <= metres }.flatMap { $0.kmh > 0 ? $0.kmh : nil }
    }

    /// The last station to fill up at for a range of so many metres from `at` on; nil when the rest of the line is within reach.
    /// `reserve` metres stay in the tank.
    public func fuelStop(from at: Double, range: Double, length: Double, reserve: Double = 30_000) -> (stop: Fuel?, missing: Bool)? {
        guard length - at > range - reserve else { return nil }
        let reachable = fuel.filter { $0.at > at && $0.at + $0.off - at <= range - reserve }
        guard let last = reachable.last else { return (fuel.first { $0.at > at }, true) }
        // the nearest to the road of those in the last quarter of the way there
        let late = reachable.filter { $0.at >= last.at - (last.at - at) / 4 }
        return (late.min { $0.off < $1.off }, false)
    }
}

extension RouteGraph {
    /// Every hazard and petrol station.
    func eachPlace(_ use: (_ kind: Int, _ at: Coordinate, _ name: () -> String) -> Void) {
        for r in regions {
            for i in 0..<r.counts.places {
                let p = r.places + i * RouteGraph.placeInts
                use(Int(p[0]), Coordinate(lat7: p[1], lon7: p[2])) { String(r.name(Int(p[3])).split(separator: "\t").first ?? "") }
            }
        }
    }

    /// The petrol stations around a place, the nearest first.
    public func fuel(near c: Coordinate, within metres: Double) -> [(name: String, position: Coordinate, metres: Double)] {
        var out: [(name: String, position: Coordinate, metres: Double)] = []
        eachPlace { kind, position, name in
            guard kind == Hazard.fuel, abs(position.latitude - c.latitude) * 111_195 <= metres else { return }
            let d = Geo.distance(c, position)
            if d <= metres { out.append((name(), position, d)) }
        }
        return out.sorted { $0.metres < $1.metres }
    }

    /// The speed limit of the road ridden, nil when it is not known.
    public func limit(at c: Coordinate, course: Double) -> Int? {
        road(at: c, course: course).flatMap { let v = flags($0.edge).maxspeed; return v > 0 ? v : nil }
    }

    /// The road ahead without a route: the road ridden, as far as it is clear how it goes on.
    public func ahead(of c: Coordinate, course: Double, metres: Double = 1200) -> [Coordinate] {
        guard let here = road(at: c, course: course) else { return [] }
        var list: [Int] = []
        var s = here.edge * 2 + (abs(Geo.angleDiff(here.course, course)) <= 90 ? 0 : 1)
        guard allowed(s) else { return [] }
        let own = Ruler(points(s)), at = s & 1 == 0 ? here.along : length(here.edge) - here.along
        var path = own.slice(min(own.length, at * own.length / max(0.1, length(here.edge))), own.length)
        var reach = own.length - at
        for _ in 0..<60 where reach < metres {
            var next = RouteGraphBuilder.onward(self, s, &list)
            if next.map({ abs(RouteGraph.turn(endBearing(s), startBearing($0))) > 60 }) ?? false && list.count > 2 { break } // the road turns off: the rider may go either way
            if next == nil {
                // another name, but plainly straight on
                let on = list.filter { $0 >> 1 != s >> 1 && allowed($0) && RouteProfile.usable(flags($0 >> 1)) }
                    .map { ($0, abs(RouteGraph.turn(endBearing(s), startBearing($0)))) }.sorted { $0.1 < $1.1 }
                if let first = on.first, first.1 < 25, on.count < 2 || on[1].1 > 50 { next = first.0 }
            }
            guard let n = next, allowed(n), n >> 1 != here.edge else { break }
            path += points(n).dropFirst()
            reach += length(n >> 1)
            s = n
        }
        return path
    }
}

/// The next change of the speed limit, for the preview of it.
public struct LimitAhead: Equatable {
    public let kmh: Int
    /// Metres to it.
    public let distance: Double
    public let isLower: Bool

    /// So many km/h over the limit are the speedometer's, not the rider's.
    public static let tolerance = 5

    /// Shown this many seconds before it, at least `least` metres.
    static let seconds = 12.0, least = 250.0
    /// Shorter pieces are gaps in the data, no signs.
    static let shortest = 40.0
    /// Easing off, not braking: m/s².
    static let easing = 1.2
}

extension RoadReport {
    /// The limit coming up, nil while it is far away or stays as it is. `current` is the one in force where the rider is.
    /// A lower one is shown early enough to reach it by easing off.
    public func limitAhead(at along: Double, speed: Double, current: Int?) -> LimitAhead? {
        guard let i = limits.firstIndex(where: { $0.from > along }) else { return nil }
        for (k, l) in limits.enumerated().dropFirst(i) {
            let end = k + 1 < limits.count ? limits[k + 1].from : length
            if end - l.from < LimitAhead.shortest { continue }
            if l.kmh == current { continue }
            guard l.kmh > 0 else { return nil } // nobody knows
            let distance = l.from - along, lower = current.map { l.kmh < $0 } ?? (speed * 3.6 > Double(l.kmh))
            let goal = Double(l.kmh) / 3.6
            var reach = max(LimitAhead.least, speed * LimitAhead.seconds)
            if speed > goal { reach = max(reach, speed * 3 + (speed * speed - goal * goal) / (2 * LimitAhead.easing)) }
            return distance <= reach ? LimitAhead(kmh: l.kmh, distance: distance, isLower: lower) : nil
        }
        return nil
    }
}
