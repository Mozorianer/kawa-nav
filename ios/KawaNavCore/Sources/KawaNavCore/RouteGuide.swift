import Foundation

public struct Coordinate: Codable, Equatable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }
}

public enum Geo {
    static let earthRadius = 6_371_000.0

    /// Metres between two points (haversine).
    public static func distance(_ a: Coordinate, _ b: Coordinate) -> Double {
        let p1 = a.latitude * .pi / 180, p2 = b.latitude * .pi / 180
        let dp = p2 - p1, dl = (b.longitude - a.longitude) * .pi / 180
        let h = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
        return 2 * earthRadius * asin(min(1, sqrt(h)))
    }

    /// Course from `a` to `b` in degrees, 0 = north, clockwise.
    public static func bearing(_ a: Coordinate, _ b: Coordinate) -> Double {
        let p1 = a.latitude * .pi / 180, p2 = b.latitude * .pi / 180
        let dl = (b.longitude - a.longitude) * .pi / 180
        let y = sin(dl) * cos(p2)
        let x = cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dl)
        let deg = atan2(y, x) * 180 / .pi
        return deg < 0 ? deg + 360 : deg
    }

    /// The change of course from `from` to `to`, −180...180; positive is to the right.
    public static func angleDiff(_ from: Double, _ to: Double) -> Double {
        var d = (to - from).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d <= -180 { d += 360 }
        return d
    }
}

/// One step of a route as a directions service gives it: the path ridden, then what to do at its end.
public struct RouteStep {
    public let path: [Coordinate]
    public let instruction: String
    /// The dash's turn id, nil when it has to be read out of the sentence.
    public let turn: Int?
    /// The instruction for the ear, nil when it is said as it is written.
    public let spoken: Spoken?

    public init(path: [Coordinate], instruction: String, turn: Int? = nil, spoken: Spoken? = nil) {
        self.path = path
        self.instruction = instruction
        self.turn = turn
        self.spoken = spoken
    }
}

/// Where the rider has to do something: metres from the route's start, the dash's turn id and the
/// service's sentence for it.
public struct Maneuver: Codable, Equatable {
    public let at: Double
    public let turn: Int
    public let instruction: String
    public var spoken: Spoken?

    init(at: Double, turn: Int, instruction: String, spoken: Spoken? = nil) {
        self.at = at
        self.turn = turn
        self.instruction = instruction
        self.spoken = spoken
    }

    func shifted(by metres: Double) -> Maneuver { Maneuver(at: at + metres, turn: turn, instruction: instruction, spoken: spoken) }
}

/// Turns a directions service's steps into dash arrows, and a position into "which arrow, how far".
///
/// Apple's MapKit gives each step a path and a sentence in the phone's language, but no maneuver
/// type. The sentence belongs to the end of its step's path (measured on real routes). The arrow is
/// read from the sentence (`ManeuverText`): Apple says "Turn right" also where the road bends by 20
/// degrees only, which the geometry alone would show as straight on. Where the sentence says nothing
/// this app knows, the change of course at the junction decides, with the Android app's thresholds
/// (`Instructions.java`).
public struct RouteGuide {
    /// Below this change of course (degrees) the road goes straight on.
    static let straight = 30.0
    /// The course into and out of a junction is taken over this many metres of path.
    static let courseOver = 20.0
    /// Arrived this close to the end.
    public static let arrivedWithin = 30.0

    public let path: [Coordinate]
    public let maneuvers: [Maneuver]
    public let length: Double
    /// Metres from the start to each point of `path`.
    private let along: [Double]
    private var segment = 0
    /// Metres along the route at the last position, nil before the first one.
    private var last: Double?

    public init(steps: [RouteStep], leftHandTraffic: Bool = false) {
        var path: [Coordinate] = []
        var ends: [Int] = [] // index of each step's last point in `path`; −1 while nothing is there yet
        for step in steps {
            for c in step.path where path.last != c { path.append(c) }
            ends.append(path.count - 1)
        }
        var along = [Double](repeating: 0, count: path.count)
        if path.count > 1 {
            for i in 1..<path.count { along[i] = along[i - 1] + Geo.distance(path[i - 1], path[i]) }
        }
        let length = along.last ?? 0
        self.path = path
        self.along = along
        self.length = length

        var list: [Maneuver] = []
        for (i, step) in steps.enumerated() where i < steps.count - 1 {
            let end = ends[i]
            if end < 1 || along[end] < 1 || along[end] > length - 1 { continue } // the start, or the end
            let at = along[end]
            let inCourse = Geo.bearing(RouteGuide.point(path, along, at - RouteGuide.courseOver), path[end])
            let outCourse = Geo.bearing(path[end], RouteGuide.point(path, along, at + RouteGuide.courseOver))
            let angle = Geo.angleDiff(inCourse, outCourse)
            let turn = step.turn ?? ManeuverText.turn(in: step.instruction, angle: angle, leftHandTraffic: leftHandTraffic)
                ?? RouteGuide.turn(angle: angle, leftHandTraffic: leftHandTraffic)
            if ManeuverText.isNothingToDo(step.instruction, turn: turn, angle: angle) { continue }
            list.append(Maneuver(at: at, turn: turn, instruction: step.instruction, spoken: step.spoken))
        }
        if length > 0 {
            list.append(Maneuver(at: length, turn: KawaProtocol.turnDestination, instruction: steps.last?.instruction ?? ""))
        }
        maneuvers = list
    }

    /// A path whose turns are known already; the last maneuver is the arrival.
    public init(path: [Coordinate], maneuvers: [Maneuver]) {
        let ruler = Ruler(path)
        self.path = path
        self.maneuvers = maneuvers
        along = ruler.along
        length = ruler.length
    }

    /// Two maneuvers this close are said together, metres.
    static let thenM = 150.0

    /// What follows so soon after the maneuver that it is said with it; not the arrival.
    public func following(_ m: Maneuver) -> Maneuver? {
        maneuvers.first { $0.at > m.at + 0.5 }.flatMap { $0.at - m.at < RouteGuide.thenM && $0.turn != KawaProtocol.turnDestination ? $0 : nil }
    }

    /// The dash's turn id for a change of course, with the Android app's thresholds.
    public static func turn(angle: Double, leftHandTraffic: Bool = false) -> Int {
        let a = abs(angle)
        let left = angle < 0
        if a < straight { return 0 }
        if a < 55 { return left ? 5 : 6 }
        if a < 125 { return left ? 1 : 2 }
        if a < 165 { return left ? 3 : 4 }
        return leftHandTraffic ? 8 : 7 // a U-turn goes across the oncoming lane
    }

    /// The point `metres` along the path, clamped to its ends.
    static func point(_ path: [Coordinate], _ along: [Double], _ metres: Double) -> Coordinate {
        guard let first = path.first, let last = path.last else { return Coordinate(latitude: 0, longitude: 0) }
        if metres <= 0 { return first }
        if metres >= (along.last ?? 0) { return last }
        var i = 1
        while i < along.count - 1 && along[i] < metres { i += 1 }
        let span = along[i] - along[i - 1]
        let f = span > 0 ? (metres - along[i - 1]) / span : 0
        return Coordinate(latitude: path[i - 1].latitude + (path[i].latitude - path[i - 1].latitude) * f,
                          longitude: path[i - 1].longitude + (path[i].longitude - path[i - 1].longitude) * f)
    }

    public struct Progress: Equatable {
        /// Metres ridden along the route.
        public let alongM: Double
        /// Metres between the position and the route.
        public let offRouteM: Double
        /// The next thing to do, nil past the destination.
        public let next: Maneuver?
        public let distanceToNextM: Double
        public let remainingM: Double
        public let arrived: Bool
    }

    /// Where `position` is on the route. Looks near the last place first, so a route that crosses or
    /// runs back along itself does not jump; a position far from there searches the whole route.
    public mutating func progress(at position: Coordinate) -> Progress {
        guard path.count > 1 else {
            return Progress(alongM: 0, offRouteM: 0, next: nil, distanceToNextM: 0, remainingM: 0, arrived: true)
        }
        // not far ahead: a round trip's end is as near to its start as its beginning, and the
        // segments of a simplified line are long
        let limit = (last ?? 0) + 3000
        let ahead = min(path.count - 2, max(segment, (along.firstIndex { $0 > limit } ?? path.count) - 1))
        var best = nearest(position, from: max(0, segment - 3), to: min(ahead, segment + 60))
        if best.off > 60 {
            let near = nearest(position, from: 0, to: ahead)
            if near.off < best.off - 20 { best = near }
            if best.off > 300 {
                let whole = nearest(position, from: 0, to: path.count - 2)
                if whole.off < best.off - 20 { best = whole }
            }
        }
        segment = best.segment
        last = best.along
        let remaining = max(0, length - best.along)
        let next = maneuvers.first { $0.at > best.along + 0.5 } ?? maneuvers.last
        return Progress(alongM: best.along, offRouteM: best.off, next: next,
                        distanceToNextM: max(0, (next?.at ?? length) - best.along), remainingM: remaining,
                        arrived: remaining < RouteGuide.arrivedWithin && best.off < 2 * RouteGuide.arrivedWithin)
    }

    private func nearest(_ p: Coordinate, from: Int, to: Int) -> (segment: Int, along: Double, off: Double) {
        var best = (segment: from, along: along[from], off: Double.infinity)
        var bestCost = Double.infinity
        guard from <= to else { return best }
        // flat metres around the position: exact enough over the few hundred metres that matter
        let mLat = 111_320.0, mLon = 111_320.0 * cos(p.latitude * .pi / 180)
        for i in from...to {
            let ax = (path[i].longitude - p.longitude) * mLon, ay = (path[i].latitude - p.latitude) * mLat
            let bx = (path[i + 1].longitude - p.longitude) * mLon, by = (path[i + 1].latitude - p.latitude) * mLat
            let dx = bx - ax, dy = by - ay
            let len2 = dx * dx + dy * dy
            let t = len2 > 0 ? max(0, min(1, -(ax * dx + ay * dy) / len2)) : 0
            let off = ((ax + t * dx) * (ax + t * dx) + (ay + t * dy) * (ay + t * dy)).squareRoot()
            let at = along[i] + t * (along[i + 1] - along[i])
            // where the route comes back along the same road, the nearer part of it is meant: a jump
            // along the route counts as a little distance from it
            let cost = off + (last.map { min(30, abs(at - $0) * 0.02) } ?? 0)
            if cost < bestCost {
                bestCost = cost
                best = (i, at, off)
            }
        }
        return best
    }
}
