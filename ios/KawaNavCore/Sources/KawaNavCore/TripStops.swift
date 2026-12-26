import Foundation

/// Trips with places the rider wants to pass, and trips that end somewhere else than they start: the places
/// are always ridden through, and where the way between them is shorter than wished, corners beside it make
/// it longer.
extension RoundTrip.Request {

    /// A round trip without places to pass: only the shape decides where it leads.
    var isPlain: Bool { vias.isEmpty && end == nil }

    /// Whether another seed gives another trip.
    public var varies: Bool { end == nil || extraM != nil }

    /// Start, the places to pass, the end.
    var anchors: [Coordinate] {
        let last = end ?? start
        return [start] + (keepOrder ? vias : RoundTrip.shortestOrder(vias, from: start, to: last)) + [last]
    }

    /// How long the trip should be, given the direct way; nil: as long as it gets.
    func wish(direct: Double) -> Double? { end == nil ? lengthM : extraM.map { direct + $0 } }

    /// Metres the trip may differ from the wish.
    var toleranceM: Double { end == nil ? lengthM * RoundTrip.tolerance : max(4000, (extraM ?? 0) * 0.2) }

    /// How far the length is from the wish beyond that, 0: near enough. 1 is as bad as a round trip of twice
    /// the length, or a detour of about three times the one asked for.
    func excess(_ length: Double, wish: Double?) -> Double {
        guard let wish else { return 0 }
        return max(0, abs(length - wish) - toleranceM) / (end == nil ? lengthM : max(20_000, 2 * (extraM ?? 0)))
    }
}

extension RoundTrip {

    /// The most places a trip can pass.
    public static let mostStops = 10

    /// The places in the order with the shortest straight lines (exact, for as many as a trip can have).
    static func shortestOrder(_ places: [Coordinate], from: Coordinate, to: Coordinate) -> [Coordinate] {
        let n = places.count
        guard n > 1, n <= 12 else { return places }
        // the shortest way over each set of places that ends at one of them
        var best = [[Double]](repeating: [Double](repeating: .infinity, count: n), count: 1 << n)
        var before = [[Int]](repeating: [Int](repeating: -1, count: n), count: 1 << n)
        let d = places.map { a in places.map { Geo.distance(a, $0) } }
        for i in 0..<n { best[1 << i][i] = Geo.distance(from, places[i]) }
        for set in 1..<(1 << n) {
            for i in 0..<n where best[set][i] < .infinity {
                for j in 0..<n where set & (1 << j) == 0 {
                    let c = best[set][i] + d[i][j], next = set | 1 << j
                    if c < best[next][j] { (best[next][j], before[next][j]) = (c, i) }
                }
            }
        }
        var set = (1 << n) - 1
        var at = (0..<n).min { best[set][$0] + Geo.distance(places[$0], to) < best[set][$1] + Geo.distance(places[$1], to) }!
        var out: [Coordinate] = []
        while at >= 0 {
            out.append(places[at])
            let was = before[set][at]
            set &= ~(1 << at)
            at = was
        }
        return out.reversed()
    }

    static func straight(_ points: [Coordinate]) -> Double { zip(points, points.dropFirst()).reduce(0) { $0 + Geo.distance($1.0, $1.1) } }

    /// A point to ride to; one that is not `fixed` only makes the trip longer and may be moved or left out.
    struct Stop {
        var at: Coordinate
        let fixed: Bool
    }

    /// The anchors with corners between them, so that the straight lines come to about `metres`. The same
    /// `random` gives the same sides, so that the length alone can be changed.
    static func layOut(_ anchors: [Coordinate], closed: Bool, metres: Double, random: Random) -> [Stop] {
        var random = random
        let gaps = Array(zip(anchors, anchors.dropFirst())), lengths = gaps.map { Geo.distance($0, $1) }
        let sum = lengths.reduce(0, +), extra = metres - sum
        let mLat = 111_195.0, mLon = mLat * cos(anchors[0].latitude * .pi / 180)
        func xy(_ c: Coordinate) -> (x: Double, y: Double) {
            ((c.longitude - anchors[0].longitude) * mLon, (c.latitude - anchors[0].latitude) * mLat)
        }
        // a trip that comes back bulges outwards; one along a line rides out on one side and back on the other
        let area = gaps.reduce(0) { $0 + xy($1.0).x * xy($1.1).y - xy($1.1).x * xy($1.0).y } / 2
        let coin = random.within(1) < 0 ? -1.0 : 1.0
        let outward = abs(area) > 0.02 * sum * sum ? (area > 0 ? 1.0 : -1.0) : coin
        let sides = gaps.map { _ in random.within(1) < 0 ? -1.0 : 1.0 }
        let order = lengths.map { $0 * (1 + random.within(0.6)) }
        let jitter = gaps.map { _ in (0..<4).map { _ in (along: random.within(0.12), out: 1 + random.within(0.12)) } }

        var share = [Double](repeating: 0, count: gaps.count)
        if extra > max(2000, 0.03 * sum) {
            // a few good detours rather than a small one everywhere
            let least = closed && gaps.count == 2 ? 2 : 1
            let many = max(least, min(gaps.count, Int(extra / 20_000) + 1))
            let chosen = gaps.indices.sorted { order[$0] > order[$1] }.prefix(many)
            let weights = chosen.map { lengths[$0] + extra / Double(many) }, all = weights.reduce(0, +)
            for (i, w) in zip(chosen, weights) { share[i] = extra * w / all }
        }
        var out: [Stop] = []
        for (i, gap) in gaps.enumerated() {
            out.append(Stop(at: gap.0, fixed: true))
            guard share[i] > 0 else { continue }
            let length = lengths[i] + share[i], a = xy(gap.0), b = xy(gap.1)
            // an arc of that length over the gap: half its angle, by halving
            var low = 0.0, high = Double.pi
            for _ in 0..<40 {
                let x = (low + high) / 2
                if sin(x) / x > lengths[i] / length { low = x } else { high = x }
            }
            let half = (low + high) / 2, radius = length / 2 / half
            let d = lengths[i], side = closed ? outward : sides[i]
            let ux = d > 1 ? (b.x - a.x) / d : 0, uy = d > 1 ? (b.y - a.y) / d : 1
            let nx = uy * side, ny = -ux * side
            let count = (length < 40_000 ? 1 : length < 120_000 ? 2 : 3) + (half > 2 ? 1 : 0)
            for k in 1...count {
                let j = jitter[i][k - 1]
                let phi = half * (2 * (Double(k) + j.along) / Double(count + 1) - 1)
                let along = radius * sin(phi), off = radius * (cos(phi) - cos(half)) * j.out
                let x = (a.x + b.x) / 2 + along * ux + off * nx, y = (a.y + b.y) / 2 + along * uy + off * ny
                out.append(Stop(at: Coordinate(latitude: anchors[0].latitude + y / mLat, longitude: anchors[0].longitude + x / mLon), fixed: false))
            }
        }
        return out + [Stop(at: anchors[anchors.count - 1], fixed: true)]
    }

    /// Finds how long the straight lines must be for the length wished: step by step, and between two that
    /// came out too short and too long, halfway.
    struct Aim {
        let least: Double
        private(set) var metres: Double
        private var short: Double?, long: Double?

        init(least: Double, wish: Double) {
            self.least = least
            metres = max(least, wish / roadFactor)
        }

        mutating func got(_ length: Double, wish: Double) {
            metres = max(metres, least)
            if length < wish { short = max(short ?? 0, metres) } else { long = min(long ?? .infinity, metres) }
            let step = metres * max(0.5, min(2, wish / length))
            if let short, let long, short < long, step <= short || step >= long { metres = (short + long) / 2 } else { metres = step }
        }

        /// A corner without a way: nearer ones may have one.
        mutating func nearer() { metres = least + (metres - least) / 2 }

        /// Other roads, other lengths.
        mutating func forget() { (short, long) = (nil, nil) }
    }

    /// The next milder kind of road, for a trip that gets too long on winding ones.
    static func milder(_ roads: Roads) -> Roads? { roads == .winding ? .mixed : roads == .mixed ? .quick : nil }

    // MARK: over a directions service

    private struct Pair: Hashable {
        let a: Double, b: Double, c: Double, d: Double
        init(_ from: Coordinate, _ to: Coordinate) { (a, b, c, d) = (from.latitude, from.longitude, to.latitude, to.longitude) }
    }

    /// The trips through the places, the best first; none when one of them has no road.
    static func tripsThrough(_ r: Request, ask: (Coordinate, Coordinate) async throws -> [Way]) async throws -> [LineRoute] {
        let anchors = r.anchors
        var known: [Pair: [Way]] = [:], left = questions
        func cached(_ a: Coordinate, _ b: Coordinate) async throws -> [Way] {
            if let ways = known[Pair(a, b)] { return ways }
            left -= 1
            let ways = try await ask(a, b)
            known[Pair(a, b)] = ways
            return ways
        }
        var direct = 0.0
        for (a, b) in zip(anchors, anchors.dropFirst()) {
            guard let quick = try await cached(a, b).min(by: { $0.seconds < $1.seconds }) else { return [] }
            direct += quick.guide.length
        }
        let wish = r.wish(direct: direct), sum = straight(anchors)
        var random = Random(state: r.seed &* 7919 &+ 17)
        var found: [(score: Double, line: LineRoute)] = []
        for _ in 0..<(wish == nil || r.roads == .quick ? 1 : 3) {
            _ = random.within(1)
            let sides = random
            var one = r, aim = Aim(least: sum, wish: wish ?? 0)
            for _ in 0..<5 {
                try Task.checkCancellation()
                let stops = layOut(anchors, closed: r.end == nil, metres: aim.metres, random: sides), corners = stops.contains { !$0.fixed }
                if corners && left < stops.count { break }
                guard let legs = try await join(stops, one, cached) else {
                    aim.nearer()
                    continue
                }
                let line = LineRoute(legs: legs).withoutSpurs(keeping: r.vias), length = line.length
                found.append((score(line, legs, r, excess: r.excess(length, wish: wish)), line))
                guard let wish, abs(length - wish) > r.toleranceM else { break }
                if !corners && length > wish {
                    guard let next = milder(one.roads) else { break }
                    one.roads = next
                    aim.forget()
                } else {
                    aim.got(length, wish: wish)
                }
            }
        }
        return found.sorted { $0.score > $1.score }.map(\.line)
    }
}

extension LineRoute {
    /// The line without its out-and-back pieces, but for those that lead to one of these places.
    func withoutSpurs(keeping places: [Coordinate]) -> LineRoute {
        if places.isEmpty { return withoutSpurs() }
        func off(_ line: LineRoute) -> [Double] {
            let r = Ruler(line.path)
            return places.map { r.nearest($0, from: 0).off }
        }
        var line = self, now = off(self)
        for s in spurs().reversed() {
            let cut = line.replacing(from: s.from, to: s.to, with: []), then = off(cut)
            if zip(now, then).allSatisfy({ $1 <= max($0, 20) + 30 }) { (line, now) = (cut, then) }
        }
        return line
    }
}
