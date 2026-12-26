import Foundation

/// Round trips from a start and a length, over a directions service (the Android app's
/// `RoundTrip.java` does the same on its offline roads): the corners of a shape are laid out around the
/// start, the service joins them, start to start, out-and-back stubs to a corner are cut away, and the
/// shape is scaled until the length comes out near the one asked for.
///
/// Such a service knows no "winding roads". So it is asked for several ways between two corners and the
/// more winding one is taken, and of several trips the most winding one stays.
public enum RoundTrip {

    public enum Roads: String, CaseIterable { case winding, mixed, quick }
    public enum Shape: String, CaseIterable { case auto, triangle, square, pentagon, circle }

    public struct Request: Equatable {
        public var start: Coordinate
        public var lengthM: Double
        public var roads = Roads.winding
        public var shape = Shape.auto
        /// Compass direction of the trip's far side, nil: any.
        public var heading: Double?
        /// As in `RouteProfile`; known on the offline roads only.
        public var avoidRough = false, avoidObstacles = false
        /// Another seed, another trip.
        public var seed: UInt64 = 0
        public var leftHandTraffic = false
        /// Places the trip has to pass. With one of them, or an `end`, shape and heading say nothing.
        public var vias: [Coordinate] = []
        /// They are ridden in the order given, not in the shortest one.
        public var keepOrder = false
        /// Where the trip ends, nil: where it starts. `lengthM` says nothing then, `extraM` does: so much
        /// longer than the direct way, nil: as the roads chosen come.
        public var end: Coordinate?
        public var extraM: Double?

        public init(start: Coordinate, lengthM: Double) {
            self.start = start
            self.lengthM = lengthM
        }
    }

    /// One way the service knows between two points.
    public struct Way {
        let guide: RouteGuide
        let seconds: Double

        public init(steps: [RouteStep], seconds: Double, leftHandTraffic: Bool = false) {
            guide = RouteGuide(steps: steps, leftHandTraffic: leftHandTraffic)
            self.seconds = seconds
        }
    }

    /// Accepted deviation from the wanted length.
    static let tolerance = 0.12
    /// Roads are this much longer than the straight lines between the corners, to begin with.
    static let roadFactor = 1.35
    /// Questions to the service for one trip, at most: it answers about fifty a minute.
    static let questions = 40

    /// The trip nearest to the wish, nil when no roads lead round. `ask` gives the ways between two
    /// points, none when there is no road, and throws when the service cannot be reached.
    public static func plan(_ r: Request, ask: (Coordinate, Coordinate) async throws -> [Way]) async throws -> LineRoute? {
        try await trips(r, ask: ask).first
    }

    /// The trips found, the best first.
    public static func trips(_ r: Request, ask: (Coordinate, Coordinate) async throws -> [Way]) async throws -> [LineRoute] {
        if !r.isPlain { return try await tripsThrough(r, ask: ask) }
        var random = Random(state: r.seed &* 7919 &+ 17)
        var found: [(score: Double, line: LineRoute)] = []
        var left = questions
        var factor = roadFactor
        for _ in 0..<(r.roads == .quick ? 1 : 3) {
            let heading = r.heading.map { $0 + random.within(20) } ?? random.within(180)
            // the jitter of each corner, drawn once so that scaling keeps the shape
            let k = corners(r)
            let jitter = (0..<k).map { _ in (angle: random.within(8), radius: 1 + random.within(0.1)) }
            for _ in 0..<4 {
                guard left > k else { break }
                try Task.checkCancellation()
                let points = layOut(r.start, perimeter: r.lengthM / factor, heading: heading, jitter: jitter)
                let stops = points.map { Stop(at: $0, fixed: false) } + [Stop(at: r.start, fixed: true)]
                guard let legs = try await join([Stop(at: r.start, fixed: true)] + stops, r, { left -= 1; return try await ask($0, $1) }) else {
                    factor *= 1.2 // a smaller shape may reach roads
                    continue
                }
                let line = LineRoute(legs: legs).withoutSpurs()
                let length = line.length, off = abs(length / r.lengthM - 1)
                found.append((score(line, legs, r, excess: max(0, off - tolerance)), line))
                if off <= tolerance { break }
                factor *= max(0.5, min(2, length / r.lengthM)) // too long: a smaller shape, too short: a wider one
            }
        }
        return found.sorted { $0.score > $1.score }.map(\.line)
    }

    /// Corners besides the start.
    static func corners(_ r: Request) -> Int {
        switch r.shape {
        case .triangle: return 2
        case .square: return 3
        case .pentagon: return 4
        case .circle: return 7
        case .auto:
            let km = r.lengthM / 1000
            return (km < 50 ? 2 : km < 140 ? 3 : 4) + (r.roads == .winding && km >= 50 ? 1 : 0)
        }
    }

    /// The corners of a regular polygon through the start, its far side in the heading (clockwise).
    static func layOut(_ start: Coordinate, perimeter: Double, heading: Double,
                       jitter: [(angle: Double, radius: Double)]) -> [Coordinate] {
        let n = Double(jitter.count + 1)
        let radius = perimeter / n / (2 * sin(.pi / n))
        let h = heading * .pi / 180
        let mLat = 111_195.0, mLon = 111_195.0 * cos(start.latitude * .pi / 180)
        return jitter.enumerated().map { i, j in
            let phi = (heading + 180 + Double(i + 1) * 360 / n + j.angle) * .pi / 180
            let x = radius * sin(h) + radius * j.radius * sin(phi), y = radius * cos(h) + radius * j.radius * cos(phi)
            return Coordinate(latitude: start.latitude + y / mLat, longitude: start.longitude + x / mLon)
        }
    }

    // MARK: the roads between the corners

    /// A piece of the trip as the service gave it, without its arrival.
    struct Leg {
        var path: [Coordinate]
        var maneuvers: [Maneuver]
        var seconds: Double
        var length: Double { Ruler(path).length }

        init(_ way: Way) {
            path = way.guide.path
            maneuvers = way.guide.maneuvers.filter { $0.turn != KawaProtocol.turnDestination && !$0.instruction.isEmpty }
            seconds = way.seconds
        }

        /// A piece of a line, with its turns.
        init(_ line: LineRoute, _ from: Double, _ to: Double, speed: Double) {
            path = line.path
            maneuvers = line.maneuvers
            seconds = line.length / speed
            keep(from, to)
        }

        mutating func keep(_ from: Double, _ to: Double) {
            let ruler = Ruler(path)
            guard ruler.length > 0 else { return }
            path = ruler.slice(from, to)
            maneuvers = maneuvers.filter { $0.at > from + 10 && $0.at < to - 10 }
                .map { Maneuver(at: $0.at - from, turn: $0.turn, instruction: $0.instruction) }
            seconds *= (to - from) / ruler.length
        }
    }

    /// From stop to stop. A corner no road leads to is left out.
    static func join(_ stops: [Stop], _ r: Request, _ ask: (Coordinate, Coordinate) async throws -> [Way]) async throws -> [Leg]? {
        var legs: [Leg] = [], ridden = Ridden(near: r.start)
        var from = stops[0]
        for to in stops.dropFirst() {
            let ways = try await ask(from.at, to.at).filter { $0.guide.length > 1 }
            guard let way = choose(ways, r.roads, ridden) else {
                if to.fixed { return nil }
                continue
            }
            var leg = Leg(way)
            // the way to a place the rider wants to see stays, even when it leads back the same road
            if !legs.isEmpty && !from.fixed { cutStub(&legs[legs.count - 1], &leg) }
            ridden.add(way.guide.path)
            legs.append(leg)
            from = to
        }
        return legs.count > (r.isPlain ? 1 : 0) ? legs : nil
    }

    static func choose(_ ways: [Way], _ roads: Roads, _ ridden: Ridden) -> Way? {
        let shortest = ways.map(\.guide.length).min() ?? 0
        func cost(_ w: Way) -> Double {
            // slower than 45 km/h: farm tracks and villages, however winding
            let slow = max(1, w.seconds * 12.5 / max(1, w.guide.length))
            let again = (1 + 2 * ridden.share(of: w.guide.path)) * (roads == .quick ? 1 : slow * slow)
            switch roads {
            case .quick: return w.seconds * again
            case .mixed: return w.guide.length / (1 + curviness(w.guide.path) / 500) * again
            case .winding: return w.guide.length / (1 + curviness(w.guide.path) / 200) * again
            }
        }
        return ways.filter { $0.guide.length <= shortest * 1.8 }.map { ($0, cost($0)) }.min { $0.1 < $1.1 }?.0
    }

    /// Where the way on from a corner goes back along the way to it, both end where the two part.
    static func cutStub(_ a: inout Leg, _ b: inout Leg) {
        let ra = Ruler(a.path), rb = Ruler(b.path)
        var back = 0.0, ahead = 0.0, s = 0.0
        while s <= min(ra.length, rb.length) - 50 {
            let hit = rb.nearest(ra.point(ra.length - s), from: max(0, ahead - 20), to: ahead + 100)
            if hit.off > 20 { break }
            (back, ahead) = (s, hit.along)
            s += 20
        }
        guard back >= 60 else { return }
        a.keep(0, ra.length - back)
        b.keep(ahead, rb.length)
    }

    // MARK: how good it is

    static func score(_ line: LineRoute, _ legs: [Leg], _ r: Request, excess: Double) -> Double {
        var again = 0.0, ridden = Ridden(near: r.start)
        for leg in legs {
            again += ridden.share(of: leg.path) * leg.length
            ridden.add(leg.path)
        }
        let length = max(1, legs.reduce(0) { $0 + $1.length })
        let bends = curviness(line.path)
        let speed = length / max(1, legs.reduce(0) { $0 + $1.seconds })
        let weight = r.roads == .winding ? 1 : r.roads == .mixed ? 0.4 : 0
        return weight * min(bends, 600) - 2500 * excess - 400 * again / length
            - (r.roads == .quick ? 0 : 60 * max(0, 12.5 - speed))
    }

    /// Degrees of bend per kilometre (`Curviness.java`): a junction, all its angle in one point, counts little.
    static func curviness(_ path: [Coordinate]) -> Double {
        let r = Ruler(path)
        guard r.length > 100 else { return 0 }
        let points = r.each(20)
        var sum = 0.0
        for i in points.indices.dropFirst().dropLast() {
            sum += min(30, abs(Geo.angleDiff(Geo.bearing(points[i - 1], points[i]), Geo.bearing(points[i], points[i + 1]))))
        }
        return sum / (max(500, r.length) / 1000)
    }

    /// The roads ridden already, as squares of 40 m; those around the start do not count.
    struct Ridden {
        private struct Cell: Hashable { let x: Int, y: Int }
        private var cells: Set<Cell> = []
        private let start: Coordinate
        private let mLon: Double

        init(near start: Coordinate) {
            self.start = start
            mLon = 111_195 * cos(start.latitude * .pi / 180)
        }

        private func cell(_ c: Coordinate) -> Cell {
            Cell(x: Int((c.longitude * mLon / 40).rounded(.down)), y: Int((c.latitude * 111_195 / 40).rounded(.down)))
        }

        private func points(_ path: [Coordinate]) -> [Coordinate] {
            Ruler(path).each(40).filter { Geo.distance($0, start) > 1000 }
        }

        mutating func add(_ path: [Coordinate]) { points(path).forEach { cells.insert(cell($0)) } }

        /// The share of the path that is ridden a second time, 0...1.
        func share(of path: [Coordinate]) -> Double {
            let list = points(path)
            guard !list.isEmpty, !cells.isEmpty else { return 0 }
            let again = list.filter { p in
                let c = cell(p)
                return (-1...1).contains { x in (-1...1).contains { y in cells.contains(Cell(x: c.x + x, y: c.y + y)) } }
            }
            return Double(again.count) / Double(list.count)
        }
    }

    /// The same numbers for the same seed (SplitMix64).
    struct Random {
        var state: UInt64

        /// −`limit`...`limit`
        mutating func within(_ limit: Double) -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            z ^= z >> 31
            return (Double(z >> 11) / Double(1 << 53) * 2 - 1) * limit
        }
    }
}
