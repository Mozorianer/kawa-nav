import Foundation

/// Where the rider has to do something on an offline route: a port of `Instructions.java`. A junction only
/// counts where there is a choice to make: following the road past side roads says nothing (`goesOn`).
/// Roundabouts are one maneuver with the number of the exit, a short link at a crossing is the turn it is part of.
public enum Instructions {

    public enum Kind: Equatable { case slight, turn, sharp, uTurn, keep, ramp, exit, merge, roundabout }

    public struct Step: Equatable {
        public let kind: Kind
        public let left: Bool
        /// The exit of a roundabout, 1 the first.
        public let exit: Int
        /// The road taken, "B 11 Kesselbergstraße", empty when it has no name.
        public let road: String
        /// The same, short for the ear: its name, or its number when it has none.
        public let voiceRoad: String
        /// The dash's turn id.
        public let turn: Int
        /// The index in the route's path.
        let at: Int
    }

    /// Two turns this close on the same side are one (the two halves of a dual carriageway), metres.
    static let mergeM = 25.0
    /// A link road up to this long between two ordinary roads is a turning lane, not a ramp.
    static let turnLaneM = 200.0

    static func steps(_ g: RouteGraph, _ r: OfflineRoute, leftHandTraffic: Bool) -> [Step] {
        var list: [Step] = [], out: [Int] = [], i = 1
        let ruler = Ruler(r.path)
        func add(_ kind: Kind, _ left: Bool, _ at: Int, _ edge: Int?, exit: Int = 0, clockwise: Bool = false) {
            list.append(Step(kind: kind, left: left, exit: exit, road: edge.map { road(g, $0) } ?? "",
                             voiceRoad: edge.map { voiceRoad(g, $0) } ?? "", turn: turn(kind, left, exit, clockwise), at: at))
        }
        while i < r.states.count {
            defer { i += 1 }
            let before = r.states[i - 1], now = r.states[i]
            if before == now { continue } // a via point within a road
            let e0 = before >> 1, e1 = now >> 1, f0 = g.flags(e0), f1 = g.flags(e1), at = r.starts[i]
            if f1.isRoundabout && !f0.isRoundabout {
                var exits = 0, sum = 0.0, j = i
                while j < r.states.count, g.flags(r.states[j] >> 1).isRoundabout {
                    let s = r.states[j]
                    let own = g.points(s)
                    for k in own.indices.dropFirst().dropLast() {
                        sum += Geo.angleDiff(Geo.bearing(own[k - 1], own[k]), Geo.bearing(own[k], own[k + 1]))
                    }
                    if j > i { sum += RouteGraph.turn(g.endBearing(r.states[j - 1]), g.startBearing(s)) }
                    g.out(g.to(s), &out)
                    if out.contains(where: { !g.flags($0 >> 1).isRoundabout && g.allowed($0) && g.flags($0 >> 1).access != 2 }) { exits += 1 }
                    j += 1
                }
                // a short piece of the ring hardly turns: then the side of the traffic says it
                let clockwise = abs(sum) > 20 ? sum > 0 : leftHandTraffic
                add(.roundabout, false, at, j < r.states.count ? r.states[j] >> 1 : nil, exit: max(1, min(12, exits)), clockwise: clockwise)
                i = j // the ring and the way out are part of it
                continue
            }
            if f1.isRoundabout { continue }

            let arriving = g.endBearing(before), angle = e0 == e1 ? 180 : RouteGraph.turn(arriving, g.startBearing(now))
            g.out(g.from(now), &out)
            let same = sameRoad(g, e0, e1), least = max(rank(f0.roadClass), rank(f1.roadClass)) + 2
            // the other ways one could take here: all of them, those that matter, and where the road ridden on goes
            var others: [Double] = [], rivals: [Double] = [], leaves = false
            for x in out where x >> 1 != e0 && x != now && g.allowed(x) && g.flags(x >> 1).access != 2 {
                let turn = RouteGraph.turn(arriving, g.startBearing(x)), f = g.flags(x >> 1)
                // past the ramps and exits of the road ridden on
                if !f0.isLink && !f1.isLink && f.isLink && (same || abs(angle) < 40) { continue }
                others.append(turn)
                if rank(f.roadClass) < least { rivals.append(turn) }
                if !same && abs(turn) < 60 && sameRoad(g, e0, x >> 1) { leaves = true }
            }
            // for forks and ramps, whose own angle can be near zero: the side of the nearest other way
            let among = others.min { abs($0 - angle) < abs($1 - angle) }.map { angle < $0 } ?? (angle < 0)
            let fast = { (f: RouteGraph.Flags) in f.roadClass == RouteGraph.motorway || f.roadClass == RouteGraph.trunk }
            var kind = Kind.turn, left = angle < 0, named = roadAfter(g, r, i)
            if e0 == e1 {
                (kind, left) = (.uTurn, !leftHandTraffic)
            } else if f1.isLink && !f0.isLink, !fast(f0), let j = turnLane(g, r, i, ruler) {
                // the turn at a crossing, taken on a lane of its own
                named = r.states[j] >> 1
                let whole = RouteGraph.turn(arriving, g.startBearing(r.states[j])), a = abs(whole)
                i = j
                if a < 40 && sameRoad(g, e0, named) { continue }
                (kind, left) = a < 40 ? (.keep, among) : (a < 55 ? .slight : a < 125 ? .turn : .sharp, whole < 0)
            } else if f1.isLink && !f0.isLink {
                if others.isEmpty && !fast(f0) { continue }
                (kind, left) = (fast(f0) ? .exit : .ramp, among)
            } else if f0.isLink && !f1.isLink && fast(f1) {
                // the ramp said already where it leads
                if let l = list.last, l.kind == .ramp || l.kind == .exit || l.kind == .keep, !l.road.isEmpty, l.road == road(g, e1) { continue }
                kind = .merge
            } else if others.isEmpty {
                continue
            } else {
                let a = abs(angle), nearest = { (l: [Double]) in l.map(abs).min() ?? .infinity }
                if !leaves && goesOn(a, same: same, rival: nearest(rivals), any: nearest(others)) { continue }
                if a < RouteGuide.straight || a < 40 && nearest(others) < 40 { (kind, left) = (.keep, among) }
                else if a < 55 { kind = .slight }
                else if a < 125 { kind = .turn }
                else if a < 165 { kind = .sharp }
                else { (kind, left) = (.uTurn, !leftHandTraffic) }
            }
            let bend: (Kind) -> Bool = { $0 == .slight || $0 == .turn || $0 == .sharp }
            if let l = list.last, l.left == left, bend(l.kind), bend(kind), ruler.along[at] - ruler.along[l.at] < mergeM { continue }
            add(kind, left, at, named)
        }
        return list
    }

    /// The way on that needs no word, `a` degrees from straight on: the rider stays on the road and nothing
    /// that could be mistaken for it leaves there. `rival` is the straightest other road that matters (not
    /// much smaller than the one ridden), `any` the straightest of all.
    static func goesOn(_ a: Double, same: Bool, rival: Double, any: Double) -> Bool {
        if a < RouteGuide.straight && rival >= 40 { return true }
        if rival == .infinity { return a < 40 || same && a < 125 && any >= 40 }
        if same { return a < 55 && rival >= a + (a < 20 ? 10 : 25) }
        return a < RouteGuide.straight && rival >= a + 20 || a < 55 && rival >= a + 35
    }

    /// How big a road is, 0 the motorway; its links count like the road.
    private static func rank(_ roadClass: Int) -> Int {
        roadClass < 10 ? roadClass / 2 : roadClass == 10 ? 5 : 6
    }

    /// One road by its number or its name, also where the other of the two changes.
    static func sameRoad(_ g: RouteGraph, _ a: Int, _ b: Int) -> Bool {
        let x = g.name(a), y = g.name(b)
        if !x.name.isEmpty && x.name == y.name { return true }
        return !Set(x.ref.split(separator: ";")).isDisjoint(with: y.ref.split(separator: ";"))
    }

    /// The edge whose name says where the way leads: a link without one leads to the road after it.
    private static func roadAfter(_ g: RouteGraph, _ r: OfflineRoute, _ i: Int) -> Int {
        (r.states[i...].first { !road(g, $0 >> 1).isEmpty || !g.flags($0 >> 1).isLink } ?? r.states[i]) >> 1
    }

    /// Where the link that begins at `i` ends as a turning lane does: short, without a fork, on an ordinary
    /// road that can only be ridden on in the lane's direction. nil: a ramp.
    private static func turnLane(_ g: RouteGraph, _ r: OfflineRoute, _ i: Int, _ ruler: Ruler) -> Int? {
        var j = i + 1, out: [Int] = []
        while j < r.states.count, ruler.along[r.starts[j]] - ruler.along[r.starts[i]] <= turnLaneM {
            let f = g.flags(r.states[j] >> 1), before = r.states[j - 1]
            if f.roadClass == RouteGraph.motorway || f.roadClass == RouteGraph.trunk || f.isRoundabout { return nil }
            g.out(g.from(r.states[j]), &out)
            for x in out where x >> 1 != before >> 1 && x != r.states[j] && g.allowed(x) && g.flags(x >> 1).access != 2 {
                if f.isLink || abs(RouteGraph.turn(g.endBearing(before), g.startBearing(x))) < 100 { return nil }
            }
            if !f.isLink { return j }
            j += 1
        }
        return nil
    }

    static func turn(_ kind: Kind, _ left: Bool, _ exit: Int, _ clockwise: Bool) -> Int {
        switch kind {
        case .turn: return left ? 1 : 2
        case .sharp: return left ? 3 : 4
        case .slight: return left ? 5 : 6
        case .uTurn: return left ? 7 : 8
        case .keep: return left ? 9 : 10
        case .ramp: return left ? 12 : 13
        case .exit: return left ? 14 : 15
        case .merge: return left ? 16 : 17
        case .roundabout: return (clockwise ? 17 : 29) + exit
        }
    }

    static func road(_ g: RouteGraph, _ edge: Int) -> String {
        let n = g.name(edge)
        let ref = n.ref.replacingOccurrences(of: ";", with: "/")
        return ref.isEmpty ? n.name : n.name.isEmpty ? ref : ref + " " + n.name
    }

    /// `road` for the ear: "Mittenwalder Straße", "B 11".
    static func voiceRoad(_ g: RouteGraph, _ edge: Int) -> String {
        let n = g.name(edge)
        return n.name.isEmpty ? String(n.ref.split(separator: ";").first ?? "") : n.name
    }
}

/// The offline roads as a directions service: ways with their sentences, as Apple gives them.
public struct OfflineDirections {
    public let graph: RouteGraph
    /// Words a maneuver in the rider's language.
    let sentence: (Instructions.Step) -> String
    /// The same for the voice.
    let spoken: (Instructions.Step) -> Spoken?

    public init(_ graph: RouteGraph, sentence: @escaping (Instructions.Step) -> String, spoken: @escaping (Instructions.Step) -> Spoken? = { _ in nil }) {
        self.graph = graph
        self.sentence = sentence
        self.spoken = spoken
    }

    public struct Answer {
        public let steps: [RouteStep]
        public let seconds: Double
        public let route: OfflineRoute
    }

    /// There are roads of ours at the place. A point on a border may lie a little outside.
    public func covers(_ c: Coordinate, within metres: Double = 400) -> Bool {
        !graph.isEmpty && graph.nearest(c, within: metres) { _, f in RouteProfile.usable(f) } != nil
    }

    public func route(_ r: Router.Request, arrival: String = "") throws -> Answer {
        let route = try Router(graph).route(r)
        return Answer(steps: steps(route, leftHandTraffic: r.leftHandTraffic, arrival: arrival), seconds: route.time, route: route)
    }

    func steps(_ route: OfflineRoute, leftHandTraffic: Bool, arrival: String) -> [RouteStep] {
        var steps: [RouteStep] = [], from = 0
        for s in Instructions.steps(graph, route, leftHandTraffic: leftHandTraffic) where s.at > from {
            steps.append(RouteStep(path: Array(route.path[from...s.at]), instruction: sentence(s), turn: s.turn, spoken: spoken(s)))
            from = s.at
        }
        if from < route.path.count { steps.append(RouteStep(path: Array(route.path[from...]), instruction: arrival)) }
        return steps
    }
}
