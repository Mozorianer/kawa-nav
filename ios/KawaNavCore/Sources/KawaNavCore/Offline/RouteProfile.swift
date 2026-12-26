import Foundation

/// What a route should look like: how fast each road is ridden and how much the router likes it. A port of
/// `RouteProfile.java`: the cost of a road is its riding time times a factor, below 1 for roads the profile
/// seeks, above 1 for those it avoids. The tables are the Android app's.
public struct RouteProfile: Equatable {
    public enum Kind: Int, CaseIterable { case fastest, curvy, extraCurvy }

    public var kind: Kind
    public var avoidMotorways: Bool
    public var avoidTolls: Bool
    public var avoidUnpaved: Bool
    /// Cobblestones, metal grids, slabs, broken asphalt: ridden only where the way round is much longer.
    public var avoidRough: Bool
    /// Speed bumps, cattle grids, fords, level crossings, slippery roads (`RouteGraph.obstacles`).
    public var avoidObstacles: Bool

    public init(_ kind: Kind, avoidMotorways: Bool = false, avoidTolls: Bool = false, avoidUnpaved: Bool = true,
                avoidRough: Bool = false, avoidObstacles: Bool = false) {
        self.kind = kind
        self.avoidMotorways = avoidMotorways
        self.avoidTolls = avoidTolls
        self.avoidUnpaved = avoidUnpaved
        self.avoidRough = avoidRough
        self.avoidObstacles = avoidObstacles
    }

    /// km/h by road class without a speed limit; then the factors by bends and by surface.
    private static let speeds: [Double] = [120, 60, 90, 50, 80, 45, 70, 40, 60, 35, 45, 30, 10, 30]
    private static let curvySpeed = [1.0, 0.95, 0.85, 0.7], surfaceSpeed = [1.0, 0.8, 0.5, 0.25]
    /// Per profile, by road class, by bends, by surface.
    private static let classFactor: [[Double]] = [
        [1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.05, 1.3, 2.0, 1.5],
        [4.0, 3.0, 2.2, 2.0, 1.5, 1.6, 1.2, 1.4, 1.15, 1.4, 1.35, 2.5, 5.0, 2.0],
        [8.0, 6.0, 4.0, 3.0, 2.0, 2.0, 1.4, 1.6, 1.2, 1.6, 1.3, 3.0, 6.0, 2.5],
    ]
    private static let curvyFactor = [[1.0, 1.0, 1.0, 1.0], [1.0, 0.75, 0.55, 0.45], [1.0, 0.6, 0.38, 0.25]]
    private static let urbanFactor = [1.0, 2.2, 3.5]
    private static let surfaceFactor = [[1.0, 1.1, 2.0, 5.0], [1.0, 1.3, 4.0, 12.0], [1.0, 1.3, 4.0, 12.0]]
    /// The winding profiles dislike towns so much that an obstacle has to weigh more to count there.
    static let obstacleFactor = [1.0, 3.0, 4.0]
    /// m/s, for the search's estimate.
    static let maxSpeed = 150 / 3.6

    static func usable(_ f: RouteGraph.Flags) -> Bool { f.access != 2 }

    /// m/s
    static func speed(_ f: RouteGraph.Flags) -> Double {
        var kmh = speeds[min(f.roadClass, 13)]
        if f.maxspeed > 0 { kmh = min(Double(f.maxspeed) * 0.95, kmh * 1.25) } else if f.isUrban { kmh = min(kmh, 40) }
        return max(5, kmh * curvySpeed[f.curvy] * surfaceSpeed[f.surface]) / 3.6
    }

    func factor(_ f: RouteGraph.Flags) -> Double {
        let p = kind.rawValue, cls = min(f.roadClass, 13)
        // in a town the bends do not count: through it on the main road
        var x = f.isUrban && !f.isMotorway ? RouteProfile.classFactor[0][cls] * RouteProfile.urbanFactor[p]
            : RouteProfile.classFactor[p][cls] * RouteProfile.curvyFactor[p][f.curvy]
        x *= RouteProfile.surfaceFactor[p][f.surface]
        if avoidUnpaved && f.surface >= 2 { x *= 5 }
        if avoidRough { x *= f.hasCobbles ? 6 : f.surface == 1 ? 3 : 1 }
        if avoidObstacles { x *= f.hazard == Hazard.Kind.ford.rawValue ? 10 : f.hazard == Hazard.Kind.slippery.rawValue ? 3 : 1 }
        if avoidMotorways && f.isMotorway { x *= 30 }
        if avoidTolls && f.isToll { x *= 30 }
        if f.access == 1 { x *= 3 }
        return x
    }

    var minFactor: Double {
        RouteProfile.classFactor[kind.rawValue].min()! * RouteProfile.curvyFactor[kind.rawValue].min()!
    }

    /// The cost per metre of every kind of road, looked up instead of worked out for each edge.
    func cost(_ f: RouteGraph.Flags, _ metres: Double) -> Double { metres / RouteProfile.speed(f) * factor(f) }

    /// Seconds of dislike for a turn of so many degrees, negative to the left.
    static func turnCost(_ angle: Double, _ leftHandTraffic: Bool) -> Double {
        let a = abs(angle), across = leftHandTraffic ? angle > 0 : angle < 0
        if a < 25 { return 0 }
        if a < 60 { return 2 }
        if a < 120 { return across ? 8 : 5 }
        if a < 170 { return across ? 15 : 10 }
        return 90
    }

    /// Seconds a turn really takes.
    static func turnTime(_ angle: Double) -> Double {
        let a = abs(angle)
        return a < 25 ? 0 : a < 60 ? 1 : a < 120 ? 4 : a < 170 ? 7 : 20
    }
}
