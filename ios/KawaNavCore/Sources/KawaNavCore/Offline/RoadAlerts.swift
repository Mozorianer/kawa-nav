import Foundation

/// What the rider sees and hears about the road ahead, and when: the rules of `CurveAlerts.java`, for the
/// hazards too. Each one is said once, a few seconds before; a bend also for coming at it too fast.
public struct RoadAlerts {

    /// Which bends are always said; any is said when the rider comes at it too fast.
    public enum Bends: Int, CaseIterable { case off, hairpins, sharp, all }

    public enum What: Equatable {
        case bend(Bend, tooFast: Bool)
        case spot(RoadReport.Spot)
    }

    public struct Notice: Equatable {
        public let what: What
        /// Metres to it, 0 within it.
        public let distance: Double
    }

    /// How far a rider at a normal pace leans, and how much faster than that is too fast.
    static let lean = 28.0, tooFast = 1.1
    static let reactionS = 2.5, braking = 3.0
    static let gap: TimeInterval = 4
    static let slowest = 2.8

    private var said: [Double] = []
    private var lastSaid = -Double.infinity

    public init() {}

    /// The line has changed (planned anew, the road ahead looked up again): what was said there stays said.
    public mutating func move(from old: RoadReport?, to new: RoadReport) {
        guard let old, old.path != new.path else { return }
        let was = Ruler(old.path), now = Ruler(new.path)
        guard now.path.count > 1 else { return }
        said = said.compactMap { at in
            let hit = now.nearest(was.point(at), from: 0)
            guard hit.off < 25 else { return nil }
            // the metres of the same thing on the new line
            let froms = new.bends.map(\.from) + new.spots.map(\.from)
            return froms.min { abs($0 - hit.along) < abs($1 - hit.along) }.flatMap { abs($0 - hit.along) < 40 ? $0 : nil }
        }
    }

    static func isTooFast(_ b: Bend, _ speed: Double) -> Bool { speed > b.speed(lean: lean) * tooFast }

    /// Metres to hear it, react and brake gently.
    static func slowing(_ speed: Double, _ to: Double) -> Double {
        speed * reactionS + max(0, speed * speed - to * to) / (2 * braking)
    }

    /// The nearest thing to show at `at` metres of the line, riding `speed` m/s; `turnAt`: the next maneuver, whose
    /// own sentence comes first.
    public static func show(_ r: RoadReport, at: Double, speed: Double, turnAt: Double = .infinity) -> Notice? {
        let window = max(150, min(600, speed * 12))
        var best: Notice?
        func offer(_ what: What, _ from: Double) {
            let d = max(0, from - at)
            if d < best?.distance ?? .infinity { best = Notice(what: what, distance: d) }
        }
        for b in r.bends where b.from > at + 5 && b.from < at + window && b.from < turnAt - 50 {
            let fast = isTooFast(b, speed)
            if b.severity >= 2 || fast { offer(.bend(b, tooFast: fast), b.from) }
        }
        for s in r.spots where s.to >= at - 10 && s.from < at + window { offer(.spot(s), s.from) }
        return best
    }

    /// What to say now, nil for nothing.
    public mutating func say(_ r: RoadReport, at: Double, speed: Double, turnAt: Double = .infinity, bends: Bends, now: TimeInterval) -> Notice? {
        guard speed >= RoadAlerts.slowest, now - lastSaid >= RoadAlerts.gap else { return nil }
        // the sentence of a maneuver is on
        if turnAt - at < max(60, speed * 5) { return nil }
        let lead = max(50, min(300, speed * 6))
        var next: (what: What, from: Double)?
        func offer(_ what: What, _ from: Double) {
            if from < next?.from ?? .infinity && !said.contains(where: { abs($0 - from) < 1 }) { next = (what, from) }
        }
        for b in r.bends where b.from > at + 5 && b.from < at + 500 && b.from < turnAt - 50 {
            let ok = b.speed(lean: RoadAlerts.lean), fast = RoadAlerts.isTooFast(b, speed)
            let kind = bends != .off && b.severity >= 4 - bends.rawValue && b.from - at <= lead
            if kind || (bends != .off && fast && b.from - at <= RoadAlerts.slowing(speed, ok)) { offer(.bend(b, tooFast: fast), b.from) }
        }
        for s in r.spots where s.from > at && s.from - at <= max(120, min(400, speed * 9)) {
            // slow enough for a bump already
            if s.kind == .bump && speed < 8.5 { continue }
            offer(.spot(s), s.from)
        }
        guard let n = next else { return nil }
        said.append(n.from)
        lastSaid = now
        return Notice(what: n.what, distance: n.from - at)
    }

    /// The bend for the dash on the way to the next maneuver (`DashArbiter.curveBeforeManeuver`).
    public static func dashBend(_ r: RoadReport, at: Double, sharpOnly: Bool) -> (turn: Int, metres: Double)? {
        r.bends.first { $0.from > at + 5 && (!sharpOnly || $0.severity >= 2) }.map { ($0.turn, $0.from - at) }
    }
}
