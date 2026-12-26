import Foundation

/// A route on the offline roads: the line to ride and the states it uses.
public struct OfflineRoute {
    public let path: [Coordinate]
    /// Seconds.
    public let time: Double
    /// Metres per level of bends, straight ... very winding.
    public let byLevel: [Double]
    let states: [Int]
    /// The index in `path` where each state starts.
    let starts: [Int]
    /// The index in `states` of the first one after each via point.
    let vias: [Int]

    /// The share on winding roads, 0...1.
    public var windingShare: Double { (byLevel[2] + byLevel[3]) / max(1, byLevel.reduce(0, +)) }
    public var length: Double { byLevel.reduce(0, +) }
}

/// Finds routes on a `RouteGraph`: a port of `Router.java`. Each leg is an A* search over states (an edge in
/// one direction), so turns, oneways and U-turns are exact. One router serves one search at a time.
public final class Router {

    public enum Failure: Error, Equatable {
        /// No road near the point with that number.
        case noRoad(Int)
        case noConnection, tooLong
    }

    public struct Request {
        public var points: [Coordinate]
        public var profile: RouteProfile
        /// The course the rider is moving in at the start, for planning anew.
        public var startCourse: Double?
        /// Above 1: roads of the legs before cost so much more (a round trip should not ride a road twice).
        public var reusePenalty = 1.0
        public var leftHandTraffic = false
        /// Seconds of dislike for edges with something in the way, nil: looked up when the profile avoids it.
        var obstacles: [Int: Double]?
        /// How far from a road a point may be, metres.
        public var reach = 2000.0

        public init(points: [Coordinate], profile: RouteProfile) {
            self.points = points
            self.profile = profile
        }
    }

    /// Seconds for starting against the rider's direction, and for turning round at a via point.
    static let turnRound = 300.0, turnRoundAtVia = 60.0
    /// States one search may touch.
    static let maxStates = 3_000_000

    private let g: RouteGraph
    private let cancelled: () -> Bool

    public init(_ g: RouteGraph, cancelled: @escaping () -> Bool = { Task.isCancelled }) {
        self.g = g
        self.cancelled = cancelled
    }

    /// The road the point most likely means: the nearest one, but no motorway or ramp when an ordinary road
    /// is nearly as close (a point under a motorway bridge).
    func snap(_ p: Coordinate, within reach: Double) -> RouteGraph.Snap? {
        guard let any = g.nearest(p, within: reach, { _, f in RouteProfile.usable(f) }) else { return nil }
        let f = g.flags(any.edge)
        guard f.isMotorway || f.isLink else { return any }
        return g.nearest(p, within: min(reach, any.distance + 40)) { _, f in RouteProfile.usable(f) && !f.isMotorway && !f.isLink } ?? any
    }

    public func route(_ r: Request) throws -> OfflineRoute {
        var snaps: [RouteGraph.Snap] = []
        for (i, p) in r.points.enumerated() {
            guard let s = snap(p, within: r.reach) else { throw Failure.noRoad(i) }
            snaps.append(s)
        }
        guard snaps.count > 1 else { throw Failure.noConnection }
        var r = r
        if r.obstacles == nil { r.obstacles = r.profile.avoidObstacles ? g.obstacles(around: r.points) : [:] }
        var legs: [Leg] = [], ridden = Set<Int>()
        for (a, b) in zip(snaps, snaps.dropFirst()) {
            // at a via point on in the direction of the arrival, rather than turning round
            let course = legs.last.map { Double(g.endBearing($0.states.last!)) } ?? r.startCourse
            let leg = try search(a, b, r, course, legs.isEmpty ? Router.turnRound : Router.turnRoundAtVia, ridden)
            if r.reusePenalty > 1 { for s in leg.states { ridden.insert(s >> 1) } }
            legs.append(leg)
        }
        return assemble(legs)
    }

    struct Leg {
        let states: [Int]
        /// Metres into the first and into the last state.
        let from, to: Double
    }

    private func search(_ from: RouteGraph.Snap, _ to: RouteGraph.Snap, _ r: Request, _ course: Double?, _ round: Double,
                        _ ridden: Set<Int>) throws -> Leg {
        let profile = r.profile
        let straight = Geo.distance(from.position, to.position)
        // a little less than the best, much faster, on long ways
        let greed = straight > 150_000 ? 1.6 : straight > 40_000 ? 1.3 : 1.0
        let perMetre = profile.minFactor / RouteProfile.maxSpeed * greed
        let mLat = 0.0111_195, mLon = mLat * cos(max(abs(from.position.latitude), abs(to.position.latitude)) * .pi / 180)
        let toLat = to.position.latitude * 1e7, toLon = to.position.longitude * 1e7
        func ahead(_ node: Int) -> Double {
            let dy = (Double(g.lat7(node)) - toLat) * mLat, dx = (Double(g.lon7(node)) - toLon) * mLon
            return (dx * dx + dy * dy).squareRoot() * perMetre
        }
        let obstacles = r.obstacles ?? [:], clear = obstacles.isEmpty, dislike = RouteProfile.obstacleFactor[profile.kind.rawValue]
        var costs: [Int32: Double] = [:] // per kind of road and metre
        func cost(_ edge: Int, _ f: RouteGraph.Flags, _ metres: Double) -> Double {
            let one: Double
            if let c = costs[f.raw] { one = c } else {
                one = profile.cost(f, 1)
                costs[f.raw] = one
            }
            return one * metres * (r.reusePenalty > 1 && ridden.contains(edge) ? r.reusePenalty : 1)
                + (clear || metres <= 0 ? 0 : (obstacles[edge] ?? 0) * dislike)
        }

        var labels = Labels(), heap = Heap()
        var best = Double.infinity, bestSlot = -1, last = -1
        // the start lies inside an edge: to either end of it
        let e0 = from.edge, f0 = g.flags(e0), len0 = g.length(e0)
        for dir in 0...1 where g.allowed(e0 * 2 + dir) {
            let s = e0 * 2 + dir
            let turned = course.map { abs(Geo.angleDiff($0, dir == 0 ? from.course : from.course + 180)) > 100 ? round : 0 } ?? 0
            if to.edge == e0 && (dir == 0 ? to.along >= from.along : to.along <= from.along) {
                let c = cost(e0, f0, abs(to.along - from.along)) + turned
                if c < best { (best, bestSlot, last) = (c, -1, s) }
            }
            let c = cost(e0, f0, dir == 0 ? len0 - from.along : from.along) + turned
            let slot = labels.slot(s)
            labels.cost[slot] = c
            heap.push(c + ahead(g.to(s)), slot)
        }

        var out: [Int] = [], pops = 0
        while let (key, slot) = heap.pop() {
            if key >= best { break }
            if labels.done[slot] { continue }
            labels.done[slot] = true
            pops += 1
            if pops % 4096 == 0 && cancelled() { throw CancellationError() }
            if labels.state.count > Router.maxStates { throw Failure.tooLong }
            let s = labels.state[slot], soFar = labels.cost[slot], arriving = g.endBearing(s)
            g.out(g.to(s), &out)
            var ways = 0
            for x in out where x >> 1 != s >> 1 && g.allowed(x) && RouteProfile.usable(g.flags(x >> 1)) { ways += 1 }
            for x in out {
                let e = x >> 1, back = e == s >> 1
                if back && ways > 0 || !g.allowed(x) { continue } // turning round only at a dead end
                let f = g.flags(e)
                if !RouteProfile.usable(f) && e != to.edge { continue }
                let angle = back ? 180 : RouteGraph.turn(arriving, g.startBearing(x))
                let here = soFar + RouteProfile.turnCost(angle, r.leftHandTraffic), len = g.length(e)
                if e == to.edge {
                    let c = here + cost(e, f, x & 1 == 0 ? to.along : len - to.along)
                    if c < best { (best, bestSlot, last) = (c, slot, x) }
                }
                let c = here + cost(e, f, len), next = labels.slot(x)
                if c < labels.cost[next] - 1e-9 {
                    labels.cost[next] = c
                    labels.parent[next] = Int32(slot)
                    labels.done[next] = false
                    heap.push(c + ahead(g.to(x)), next)
                }
            }
        }
        guard last >= 0 else { throw Failure.noConnection }
        var states = [last], at = bestSlot
        while at >= 0 {
            states.append(labels.state[at])
            at = Int(labels.parent[at])
        }
        states.reverse()
        return Leg(states: states, from: states[0] & 1 == 0 ? from.along : len0 - from.along,
                   to: last & 1 == 0 ? to.along : g.length(to.edge) - to.along)
    }

    // MARK: the line

    private func assemble(_ legs: [Leg]) -> OfflineRoute {
        var path: [Coordinate] = [], states: [Int] = [], starts: [Int] = [], vias: [Int] = []
        var time = 0.0, byLevel = [0.0, 0, 0, 0]
        for leg in legs {
            for (i, s) in leg.states.enumerated() {
                let f = g.flags(s >> 1), len = g.length(s >> 1)
                let a = i == 0 ? leg.from : 0, b = max(a, i == leg.states.count - 1 ? leg.to : len)
                if let p = states.last {
                    time += RouteProfile.turnTime(p >> 1 == s >> 1 && p != s ? 180 : p == s ? 0 : RouteGraph.turn(g.endBearing(p), g.startBearing(s)))
                }
                states.append(s)
                starts.append(max(0, path.count - 1))
                var points = g.points(s)
                if a > 0 || b < len {
                    let ruler = Ruler(points), scale = ruler.length / max(0.1, len)
                    points = ruler.slice(a * scale, b * scale)
                }
                for c in points where path.last != c { path.append(c) }
                time += (b - a) / RouteProfile.speed(f)
                byLevel[f.curvy] += b - a
            }
            vias.append(states.count)
        }
        return OfflineRoute(path: path, time: time, byLevel: byLevel, states: states, starts: starts, vias: vias)
    }

    // MARK: the search's memory

    /// What is known of the states touched: open addressing from a state to its slot.
    private struct Labels {
        private var keys = [Int32](repeating: -1, count: 1 << 14)
        private var slots = [Int32](repeating: 0, count: 1 << 14)
        var state: [Int] = [], cost: [Double] = [], parent: [Int32] = [], done: [Bool] = []

        private static func hash(_ s: Int32) -> Int {
            let m = UInt32(bitPattern: s) &* 0x9E37_79B1
            return Int(m ^ m >> 15)
        }

        mutating func slot(_ s: Int) -> Int {
            let key = Int32(truncatingIfNeeded: s), mask = keys.count - 1
            var h = Labels.hash(key) & mask
            while keys[h] != -1 {
                if keys[h] == key { return Int(slots[h]) }
                h = (h + 1) & mask
            }
            let slot = state.count
            state.append(s)
            cost.append(.infinity)
            parent.append(-1)
            done.append(false)
            keys[h] = key
            slots[h] = Int32(slot)
            if state.count * 2 > keys.count { grow() }
            return slot
        }

        private mutating func grow() {
            let (old, was) = (keys, slots), size = old.count * 2
            keys = [Int32](repeating: -1, count: size)
            slots = [Int32](repeating: 0, count: size)
            for i in old.indices where old[i] != -1 {
                var h = Labels.hash(old[i]) & (size - 1)
                while keys[h] != -1 { h = (h + 1) & (size - 1) }
                keys[h] = old[i]
                slots[h] = was[i]
            }
        }
    }

    private struct Heap {
        private var list: [(key: Double, slot: Int)] = []

        mutating func push(_ key: Double, _ slot: Int) {
            list.append((key, slot))
            var i = list.count - 1
            while i > 0 {
                let up = (i - 1) / 2
                if list[up].key <= key { break }
                list[i] = list[up]
                i = up
            }
            list[i] = (key, slot)
        }

        mutating func pop() -> (Double, Int)? {
            guard let top = list.first, let end = list.popLast() else { return nil }
            guard !list.isEmpty else { return (top.key, top.slot) }
            var i = 0
            while true {
                var c = 2 * i + 1
                if c >= list.count { break }
                if c + 1 < list.count && list[c + 1].key < list[c].key { c += 1 }
                if list[c].key >= end.key { break }
                list[i] = list[c]
                i = c
            }
            list[i] = end
            return (top.key, top.slot)
        }
    }
}
