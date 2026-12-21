import Foundation

public struct Coordinate: Equatable {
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

    public init(path: [Coordinate], instruction: String) {
        self.path = path
        self.instruction = instruction
    }
}

/// Where the rider has to do something: metres from the route's start, the dash's turn id and the
/// service's sentence for it.
public struct Maneuver: Equatable {
    public let at: Double
    public let turn: Int
    public let instruction: String
}

/// Turns a directions service's steps into dash arrows, and a position into "which arrow, how far".
///
/// Apple's MapKit gives each step a path and a sentence in the phone's language, but no maneuver
/// type. The arrow therefore comes from the geometry: the change of course where one step's path
/// ends and the next begins, with the Android app's thresholds (`Instructions.java`). The sentence
/// is read only for roundabouts, whose exit number no geometry gives.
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
            let turn = RoundaboutText.exit(in: step.instruction).map { exit in
                // driven anticlockwise where traffic keeps right, clockwise where it keeps left
                (leftHandTraffic ? 17 : 29) + exit
            } ?? RouteGuide.turn(angle: angle, leftHandTraffic: leftHandTraffic)
            list.append(Maneuver(at: at, turn: turn, instruction: step.instruction))
        }
        if length > 0 {
            list.append(Maneuver(at: length, turn: KawaProtocol.turnDestination, instruction: steps.last?.instruction ?? ""))
        }
        maneuvers = list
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
        var best = nearest(position, from: max(0, segment - 3), to: min(path.count - 2, segment + 60))
        if best.off > 60 {
            let whole = nearest(position, from: 0, to: path.count - 2)
            if whole.off < best.off - 20 { best = whole }
        }
        segment = best.segment
        let remaining = max(0, length - best.along)
        let next = maneuvers.first { $0.at > best.along + 0.5 } ?? maneuvers.last
        return Progress(alongM: best.along, offRouteM: best.off, next: next,
                        distanceToNextM: max(0, (next?.at ?? length) - best.along), remainingM: remaining,
                        arrived: remaining < RouteGuide.arrivedWithin && best.off < 2 * RouteGuide.arrivedWithin)
    }

    private func nearest(_ p: Coordinate, from: Int, to: Int) -> (segment: Int, along: Double, off: Double) {
        var best = (segment: from, along: along[from], off: Double.infinity)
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
            if off < best.off {
                best = (i, along[i] + t * (along[i + 1] - along[i]), off)
            }
        }
        return best
    }
}

/// Reads a roundabout's exit number out of a directions sentence, in the app's nine languages:
/// "At the roundabout, take the second exit" → 2. Nil when the sentence names no roundabout or no
/// exit this table knows; the arrow then comes from the geometry.
public enum RoundaboutText {
    static let roundabout = ["roundabout", "traffic circle", "rotary", "kreisverkehr", "kreisel", "rotatoria", "rotonda",
                             "rond-point", "giratoire", "glorieta", "rotonde", "rotunda", "rotatória", "rondo", "rondzie",
                             "rondell", "cirkulationsplats"]

    /// Ordinal stems per exit number, 1...8: en, de, it, fr, es, nl, pt, pl, sv.
    static let ordinals: [[String]] = [
        ["first", "1st", "erste", "prima", "premi", "primera", "eerste", "primeira", "pierwsz", "första"],
        ["second", "2nd", "zweite", "seconda", "deuxième", "segunda", "tweede", "drug", "andra"],
        ["third", "3rd", "dritte", "terza", "troisième", "tercera", "derde", "terceira", "trzeci", "tredje"],
        ["fourth", "4th", "vierte", "quarta", "quatrième", "cuarta", "vierde", "czwart", "fjärde"],
        ["fifth", "5th", "fünfte", "quinta", "cinquième", "vijfde", "piąt", "femte"],
        ["sixth", "6th", "sechste", "sesta", "sixième", "sexta", "zesde", "szóst", "sjätte"],
        ["seventh", "7th", "siebte", "settima", "septième", "séptima", "zevende", "sétima", "siódm", "sjunde"],
        ["eighth", "8th", "achte", "ottava", "huitième", "octava", "achtste", "oitava", "ósm", "åttonde"],
    ]

    public static func exit(in sentence: String) -> Int? {
        let s = sentence.lowercased()
        guard roundabout.contains(where: { s.contains($0) }) else { return nil }
        for (i, stems) in ordinals.enumerated() where stems.contains(where: { s.contains($0) }) {
            return i + 1
        }
        // "take exit 3", "3. Ausfahrt", "3e afslag": the first number from 1 to 12 that stands alone
        var digits = ""
        for ch in s + " " {
            if ch.isNumber {
                digits.append(ch)
            } else {
                if let n = Int(digits), (1...12).contains(n) { return n }
                digits = ""
            }
        }
        return nil
    }
}
