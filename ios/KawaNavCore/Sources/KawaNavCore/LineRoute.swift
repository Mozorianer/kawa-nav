import Foundation

/// A line to ride exactly as it is (a GPX track), with the turns on it.
///
/// The line alone does not say where a junction is and where only a bend. A directions service does:
/// it is asked for short pieces of the line (`Leg`), and where its way is the line's, its sentences
/// count (`apply`). Where it would ride another way, the piece is halved and asked again
/// (`halves`); what is left keeps the arrows of the line's abrupt bends, without a sentence.
/// Saved with its turns, the route needs no network when it is ridden.
public struct LineRoute: Codable, Equatable {

    /// A piece of the line, metres from its start.
    public struct Leg: Codable, Equatable {
        public let from: Double
        public let to: Double
    }

    /// The first pieces are about this long; none gets shorter than `shortest`.
    static let legM = 5000.0, shortest = 500.0
    /// Pieces reach into the next one, so that a junction where they meet is inside one of them.
    static let overlapM = 200.0
    /// The service's way is the line's while the two are this close.
    static let sameRoadM = 40.0
    /// It takes a bend of the line when it comes this close to it.
    static let sameBendM = 15.0
    /// Two turns closer than this are the same one.
    static let sameTurnM = 40.0

    public let path: [Coordinate]
    /// Without the destination.
    public private(set) var maneuvers: [Maneuver]
    /// Pieces not asked about yet.
    public private(set) var open: [Leg]
    /// Metres asked about in all, nil for the whole line (also in files saved before this was kept).
    private var askedM: Double?
    /// Seconds and metres of the pieces the service knew.
    private var knownS = 0.0, knownM = 0.0

    public init(line: [Coordinate]) {
        path = LineRoute.simplify(line, within: 3)
        maneuvers = []
        open = []
        let ruler = Ruler(path)
        maneuvers = LineRoute.bends(ruler)
        let n = max(1, Int((ruler.length / LineRoute.legM).rounded()))
        open = (0..<n).map { Leg(from: ruler.length * Double($0) / Double(n), to: ruler.length * Double($0 + 1) / Double(n)) }
    }

    /// A trip whose ways came from the service, one after the other. Its turns are known but where two of
    /// them meet: only there it is asked again.
    init(legs: [RoundTrip.Leg], within metres: Double = 3) {
        var path: [Coordinate] = [], list: [Maneuver] = [], at = 0.0, joints: [Double] = []
        func add(_ piece: [Coordinate]) {
            for c in LineRoute.simplify(piece, within: metres) where path.last != c {
                if let last = path.last { at += Geo.distance(last, c) }
                path.append(c)
            }
        }
        for leg in legs {
            if !path.isEmpty { joints.append(at) }
            // the points of the turns stay, so that their metres are exact on the simpler line
            let ruler = Ruler(leg.path)
            var from = 0.0
            for m in leg.maneuvers {
                add(ruler.slice(from, m.at))
                list.append(Maneuver(at: at, turn: m.turn, instruction: m.instruction, spoken: m.spoken))
                from = m.at
            }
            add(ruler.slice(from, ruler.length))
            knownS += leg.seconds
            knownM += ruler.length
        }
        let ruler = Ruler(path)
        let bends = LineRoute.bends(ruler).filter { b in
            joints.contains { abs($0 - b.at) < 100 } && !list.contains { abs($0.at - b.at) < LineRoute.sameTurnM }
        }
        self.path = path
        maneuvers = (list + bends).sorted { $0.at < $1.at }
        open = joints.map { Leg(from: max(0, $0 - 600), to: min(ruler.length, $0 + 400)) }.filter { $0.to - $0.from > 100 }
        askedM = open.reduce(0) { $0 + $1.to - $1.from }
    }

    /// How much of the asking is done, 0...1. In metres, so that a piece asked again in halves does not
    /// take it back.
    public var checked: Double {
        guard !open.isEmpty else { return 1 }
        let left = open.reduce(0) { $0 + $1.to - $1.from }
        return max(0, min(1, 1 - left / max(1, askedM ?? length)))
    }

    public var length: Double { Ruler(path).length }

    /// The time for the whole line: the service's for what it knew, else 55 km/h.
    public var travelTime: Double {
        let length = length
        return knownM > 500 ? length * knownS / knownM : length / (55 / 3.6)
    }

    // MARK: asking the service

    /// The line's piece the service is asked for: its two ends, in riding order.
    public func ends(of leg: Leg) -> (Coordinate, Coordinate) {
        let r = Ruler(path)
        return (r.point(leg.from), r.point(min(r.length, leg.to + LineRoute.overlapM)))
    }

    /// Takes the service's way for the first open piece: true when it is the line's way, else the
    /// piece is halved, or given up when it is short.
    @discardableResult
    public mutating func apply(_ steps: [RouteStep], seconds: Double, leftHandTraffic: Bool = false) -> Bool {
        guard let leg = open.first else { return false }
        let ruler = Ruler(path)
        let end = min(ruler.length, leg.to + LineRoute.overlapM)
        let piece = ruler.slice(leg.from, end), answer = steps.flatMap { $0.path }
        guard answer.count > 1, piece.count > 1, LineRoute.close(answer, to: piece), LineRoute.close(piece, to: answer) else {
            giveUp()
            return false
        }
        open.removeFirst()
        knownS += seconds
        knownM += end - leg.from
        // Where its way takes the same bend and says nothing, it is only a bend. One it does not take (it
        // stayed on a street beside the line's) keeps its arrow.
        let way = Ruler(answer)
        maneuvers.removeAll {
            $0.instruction.isEmpty && $0.at >= leg.from && $0.at <= end
                && way.nearest(ruler.point($0.at), from: 0).off <= LineRoute.sameBendM
        }
        let part = Ruler(piece)
        var searchFrom = 0.0
        for step in steps.dropLast() {
            guard let junction = step.path.last, !step.instruction.isEmpty else { continue }
            let hit = part.nearest(junction, from: searchFrom, skip: 0.005)
            searchFrom = hit.along
            if hit.along < 5 || hit.along > part.length - 5 { continue } // the piece's own start and end
            let at = leg.from + hit.along
            if maneuvers.contains(where: { abs($0.at - at) < LineRoute.sameTurnM && !$0.instruction.isEmpty }) { continue }
            let angle = ruler.bend(at, over: RouteGuide.courseOver)
            let turn = step.turn ?? ManeuverText.turn(in: step.instruction, angle: angle, leftHandTraffic: leftHandTraffic)
                ?? RouteGuide.turn(angle: angle, leftHandTraffic: leftHandTraffic)
            if ManeuverText.isNothingToDo(step.instruction, turn: turn, angle: angle) { continue }
            maneuvers.append(Maneuver(at: at, turn: turn, instruction: step.instruction, spoken: step.spoken))
        }
        let named = maneuvers.filter { !$0.instruction.isEmpty }
        maneuvers.removeAll { m in m.instruction.isEmpty && named.contains { abs($0.at - m.at) < LineRoute.sameTurnM } }
        maneuvers.sort { $0.at < $1.at }
        return true
    }

    /// The service has no answer for the first open piece: asked again in halves, or left as it is.
    public mutating func giveUp() {
        guard let leg = open.first else { return }
        open.removeFirst()
        let middle = (leg.from + leg.to) / 2
        guard leg.to - leg.from >= 2 * LineRoute.shortest else { return }
        open.insert(contentsOf: [Leg(from: leg.from, to: middle), Leg(from: middle, to: leg.to)], at: 0)
    }

    // MARK: changing it

    /// The piece to plan anew so that the line leads through `point`: from `from` to `to` metres.
    public func detour(through point: Coordinate) -> (from: Double, to: Double) {
        let r = Ruler(path)
        let hit = r.nearest(point, from: 0, skip: 0.0001)
        let reach = max(1000, 1.5 * hit.off)
        return (max(0, hit.along - reach), min(r.length, hit.along + reach))
    }

    /// The line with that piece replaced by the service's ways to the point and on from it.
    public func replacing(from: Double, to: Double, with ways: [RoundTrip.Way]) -> LineRoute {
        let speed = max(5, length / max(1, travelTime))
        var legs: [RoundTrip.Leg] = []
        for way in ways {
            var leg = RoundTrip.Leg(way)
            if !legs.isEmpty { RoundTrip.cutStub(&legs[legs.count - 1], &leg) }
            legs.append(leg)
        }
        if from > 1 { legs.insert(RoundTrip.Leg(self, 0, from, speed: speed), at: 0) }
        if to < length - 1 { legs.append(RoundTrip.Leg(self, to, length, speed: speed)) }
        let changed = LineRoute(legs: legs)
        // turns not looked up yet would be lost: all of it is asked again
        return open.isEmpty ? changed : LineRoute(line: changed.path)
    }

    /// The other way round. Its turns are other ones, to be asked for again.
    public var reversed: LineRoute { LineRoute(line: path.reversed()) }

    // MARK: riding it

    /// Where to join the line from `position`: the nearest point of what is still to ride after
    /// `after` metres, a little further on so that the way there does not turn round. Metres.
    /// A round trip ends where it starts: what comes sooner on the line is preferred, much more so when
    /// the rider only left it for a moment (`back`), who wants to miss as little as possible.
    public func joining(from position: Coordinate, after: Double = 0, back: Bool = false) -> (at: Double, off: Double) {
        let r = Ruler(path)
        let hit = r.nearest(position, from: after, skip: back ? 0.05 : 0.001)
        if hit.off <= 60 { return (hit.along, hit.off) }
        return (min(hit.along + 200, r.length), hit.off)
    }

    public func point(at metres: Double) -> Coordinate { Ruler(path).point(metres) }

    public func piece(from: Double, to: Double) -> [Coordinate] { Ruler(path).slice(from, to) }

    /// The guide over the line from `at` metres on, after the way that leads there.
    public func guide(from at: Double = 0, approach: [RouteStep] = [], leftHandTraffic: Bool = false,
                      arrival: String = "") -> RouteGuide {
        let ruler = Ruler(path)
        let lead = RouteGuide(steps: approach, leftHandTraffic: leftHandTraffic)
        let rest = ruler.slice(at, ruler.length)
        let gap = lead.path.last.flatMap { a in rest.first.map { Geo.distance(a, $0) } } ?? 0
        let shift = lead.length + gap - at
        // the way there ends with an arrival, which is none here
        var list = lead.maneuvers.filter { $0.turn != KawaProtocol.turnDestination }
        list += maneuvers.filter { $0.at > at + 1 }.map { $0.shifted(by: shift) }
        let total = ruler.length + shift
        list.append(Maneuver(at: total, turn: KawaProtocol.turnDestination, instruction: arrival))
        return RouteGuide(path: lead.path + rest, maneuvers: list)
    }

    // MARK: geometry

    /// The abrupt bends: at least 55 degrees within a few metres, which a bend of a road seldom has.
    private static func bends(_ r: Ruler) -> [Maneuver] {
        var out: [(at: Double, angle: Double)] = []
        for i in r.path.indices.dropFirst().dropLast() {
            let at = r.along[i], angle = r.bend(at, over: 15)
            guard abs(angle) >= 55 else { continue }
            if let last = out.last, at - last.at < sameTurnM {
                if abs(angle) > abs(last.angle) { out[out.count - 1] = (at, angle) }
            } else {
                out.append((at, angle))
            }
        }
        return out.map { Maneuver(at: $0.at, turn: RouteGuide.turn(angle: $0.angle), instruction: "") }
    }

    /// Every point of `a` (looked at each 40 m) is on the road of `b`.
    static func close(_ a: [Coordinate], to b: [Coordinate]) -> Bool {
        let ra = Ruler(a), rb = Ruler(b)
        var at = 0.0
        while at <= ra.length {
            if rb.nearest(ra.point(at), from: 0).off > sameRoadM { return false }
            at += 40
        }
        return true
    }

    /// The line with only the points that matter (Douglas-Peucker, as `TrackRoute.java`).
    static func simplify(_ line: [Coordinate], within metres: Double) -> [Coordinate] {
        guard line.count > 2 else { return line }
        var keep = [Bool](repeating: false, count: line.count)
        keep[0] = true
        keep[line.count - 1] = true
        var stack = [(0, line.count - 1)]
        while let (a, b) = stack.popLast() {
            guard b > a + 1 else { continue }
            var worst = -1.0, at = a
            let piece = Ruler([line[a], line[b]])
            for i in (a + 1)..<b {
                let off = piece.nearest(line[i], from: 0).off
                if off > worst { (worst, at) = (off, i) }
            }
            if worst > metres {
                keep[at] = true
                stack.append((a, at))
                stack.append((at, b))
            }
        }
        return line.indices.filter { keep[$0] }.map { line[$0] }
    }
}

/// A line with the metres along it.
struct Ruler {
    let path: [Coordinate]
    let along: [Double]

    init(_ path: [Coordinate]) {
        self.path = path
        var along = [Double](repeating: 0, count: path.count)
        if path.count > 1 {
            for i in 1..<path.count { along[i] = along[i - 1] + Geo.distance(path[i - 1], path[i]) }
        }
        self.along = along
    }

    var length: Double { along.last ?? 0 }

    /// The first index whose metres are beyond `metres`.
    private func index(after metres: Double) -> Int {
        var lo = 0, hi = along.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if along[mid] > metres { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }

    func point(_ metres: Double) -> Coordinate {
        guard let first = path.first, let last = path.last else { return Coordinate(latitude: 0, longitude: 0) }
        if metres <= 0 { return first }
        if metres >= length { return last }
        let i = index(after: metres)
        let f = (metres - along[i - 1]) / (along[i] - along[i - 1])
        return Coordinate(latitude: path[i - 1].latitude + (path[i].latitude - path[i - 1].latitude) * f,
                          longitude: path[i - 1].longitude + (path[i].longitude - path[i - 1].longitude) * f)
    }

    func slice(_ from: Double, _ to: Double) -> [Coordinate] {
        var out = [point(from)]
        var i = index(after: from)
        while i < path.count && along[i] < to {
            out.append(path[i])
            i += 1
        }
        let end = point(to)
        if out.last != end { out.append(end) }
        return out
    }

    /// The points at every `step` metres, and the end.
    func each(_ step: Double) -> [Coordinate] {
        guard path.count > 1 else { return path }
        var out: [Coordinate] = [], i = 1, at = 0.0
        while at < length {
            while i < path.count - 1 && along[i] <= at { i += 1 }
            let span = along[i] - along[i - 1], f = span > 0 ? (at - along[i - 1]) / span : 0
            out.append(Coordinate(latitude: path[i - 1].latitude + (path[i].latitude - path[i - 1].latitude) * f,
                                  longitude: path[i - 1].longitude + (path[i].longitude - path[i - 1].longitude) * f))
            at += step
        }
        return out + [path[path.count - 1]]
    }

    /// The change of course at `metres`, between the `over` metres before and after.
    func bend(_ metres: Double, over: Double) -> Double {
        let p = point(metres)
        return Geo.angleDiff(Geo.bearing(point(metres - over), p), Geo.bearing(p, point(metres + over)))
    }

    /// The nearest place on the line at or after `from` metres (and before `to`). Each metre skipped after
    /// `from` counts as `skip` metres away.
    func nearest(_ p: Coordinate, from: Double, to: Double = .infinity, skip: Double = 0) -> (along: Double, off: Double) {
        guard path.count > 1 else { return (0, path.first.map { Geo.distance($0, p) } ?? .infinity) }
        var best = (along: from, off: Double.infinity), bestCost = Double.infinity
        let mLat = 111_320.0, mLon = 111_320.0 * cos(p.latitude * .pi / 180)
        for i in max(0, index(after: from) - 1)..<(path.count - 1) {
            if along[i] > to { break }
            let ax = (path[i].longitude - p.longitude) * mLon, ay = (path[i].latitude - p.latitude) * mLat
            let dx = (path[i + 1].longitude - path[i].longitude) * mLon, dy = (path[i + 1].latitude - path[i].latitude) * mLat
            let len2 = dx * dx + dy * dy, span = along[i + 1] - along[i]
            var t = len2 > 0 ? max(0, min(1, -(ax * dx + ay * dy) / len2)) : 0
            if span > 0, along[i] + t * span < from { t = min(1, (from - along[i]) / span) }
            let off = ((ax + t * dx) * (ax + t * dx) + (ay + t * dy) * (ay + t * dy)).squareRoot()
            let cost = off + skip * (along[i] + t * span - from)
            if cost < bestCost { (best, bestCost) = ((along[i] + t * span, off), cost) }
        }
        return best
    }
}
