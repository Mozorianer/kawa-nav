import Foundation

/// Where the rider has to do something on an offline route: a port of `Instructions.java`. A junction only
/// counts where there is a choice to make. Roundabouts are one maneuver with the number of the exit.
public enum Instructions {

    public enum Kind: Equatable { case slight, turn, sharp, uTurn, keep, ramp, exit, merge, roundabout }

    public struct Step: Equatable {
        public let kind: Kind
        public let left: Bool
        /// The exit of a roundabout, 1 the first.
        public let exit: Int
        /// The road taken, "B 11 Kesselbergstraße", empty when it has no name.
        public let road: String
        /// The dash's turn id.
        public let turn: Int
        /// The index in the route's path.
        let at: Int
    }

    /// Two turns this close on the same side are one (the two halves of a dual carriageway), metres.
    static let mergeM = 25.0

    static func steps(_ g: RouteGraph, _ r: OfflineRoute, leftHandTraffic: Bool) -> [Step] {
        var list: [Step] = [], out: [Int] = [], i = 1
        let ruler = Ruler(r.path)
        func add(_ kind: Kind, _ left: Bool, _ at: Int, _ road: String, exit: Int = 0, clockwise: Bool = false) {
            list.append(Step(kind: kind, left: left, exit: exit, road: road, turn: turn(kind, left, exit, clockwise), at: at))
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
                add(.roundabout, false, at, j < r.states.count ? road(g, r.states[j] >> 1) : "", exit: max(1, min(12, exits)), clockwise: clockwise)
                i = j // the ring and the way out are part of it
                continue
            }
            if f1.isRoundabout { continue }

            let arriving = g.endBearing(before), angle = e0 == e1 ? 180 : RouteGraph.turn(arriving, g.startBearing(now))
            g.out(g.from(now), &out)
            let others = out.filter { $0 >> 1 != e0 && $0 != now && g.allowed($0) && g.flags($0 >> 1).access != 2 }
                .map { RouteGraph.turn(arriving, g.startBearing($0)) }
            // for forks and ramps, whose own angle can be near zero: the side of the nearest other way
            let among = others.min { abs($0 - angle) < abs($1 - angle) }.map { angle < $0 } ?? (angle < 0)
            let fast = { (f: RouteGraph.Flags) in f.roadClass == RouteGraph.motorway || f.roadClass == RouteGraph.trunk }
            var kind = Kind.turn, left = angle < 0
            if e0 == e1 {
                (kind, left) = (.uTurn, !leftHandTraffic)
            } else if f1.isLink && !f0.isLink {
                if others.isEmpty { continue }
                (kind, left) = (fast(f0) ? .exit : .ramp, among)
            } else if f0.isLink && !f1.isLink && fast(f1) {
                kind = .merge
            } else if others.isEmpty {
                continue
            } else {
                let a = abs(angle), straightOn = others.contains { abs($0) < 40 }
                if a < RouteGuide.straight && !straightOn { continue } // the obvious way on
                // the same road straight on, a side road leaving at a small angle
                if a < 20, g.nameNumber(e0) == g.nameNumber(e1), g.nameNumber(e1) != 0, others.allSatisfy({ abs($0) > a + 10 }) { continue }
                if a < 40 && straightOn { (kind, left) = (.keep, among) }
                else if a < 55 { kind = .slight }
                else if a < 125 { kind = .turn }
                else if a < 165 { kind = .sharp }
                else { (kind, left) = (.uTurn, !leftHandTraffic) }
            }
            let bend: (Kind) -> Bool = { $0 == .slight || $0 == .turn || $0 == .sharp }
            if let l = list.last, l.left == left, bend(l.kind), bend(kind), ruler.along[at] - ruler.along[l.at] < mergeM { continue }
            add(kind, left, at, road(g, e1))
        }
        return list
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
}

/// The offline roads as a directions service: ways with their sentences, as Apple gives them.
public struct OfflineDirections {
    public let graph: RouteGraph
    /// Words a maneuver in the rider's language.
    let sentence: (Instructions.Step) -> String

    public init(_ graph: RouteGraph, sentence: @escaping (Instructions.Step) -> String) {
        self.graph = graph
        self.sentence = sentence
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
            steps.append(RouteStep(path: Array(route.path[from...s.at]), instruction: sentence(s), turn: s.turn))
            from = s.at
        }
        if from < route.path.count { steps.append(RouteStep(path: Array(route.path[from...]), instruction: arrival)) }
        return steps
    }
}
