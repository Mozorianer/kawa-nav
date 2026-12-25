import Foundation

/// What the dash shows this second. The rules about precedence, distances and windows live here, not
/// in the app's services, as in the Android app's `DashArbiter.java`. On iOS there is one source so
/// far, KawaNav's own navigation: iOS gives an app no way to read another app's notifications, so
/// Google Maps' directions cannot be passed on as on Android.
public enum DashArbiter {
    /// While navigating a bend is shown this close at most, and only when it starts this clearly before the maneuver.
    static let navBendShowM = 300.0, navBendBeforeManeuverM = 50.0

    /// One frame's content: a turn id (`KawaProtocol.turnNames`) and its distance in metres.
    public struct Output: Equatable {
        public let turn: Int
        public let distanceM: Int
        public let source: String

        public init(turn: Int, distanceM: Int, source: String) {
            self.turn = turn
            self.distanceM = distanceM
            self.source = source
        }

        /// For the log: "Nav: Left in 300 m".
        public var description: String {
            let name = turn >= 0 && turn < KawaProtocol.turnNames.count ? KawaProtocol.turnNames[turn] : "?"
            return "\(source): \(name)" + (distanceM >= 0 ? " in \(distanceM) m" : "")
        }

        /// The frame for the meter.
        public var frame: [UInt8] {
            KawaProtocol.naviFrame(turn: turn, metres: max(0, distanceM))
        }
    }

    /// KawaNav's own navigation as it stands now.
    public struct Nav: Equatable {
        public var turn: Int
        public var distanceM: Double
        public var arrived: Bool

        public init(turn: Int, distanceM: Double, arrived: Bool = false) {
            self.turn = turn
            self.distanceM = distanceM
            self.arrived = arrived
        }
    }

    /// Everything the decision looks at, this second.
    public struct Inputs {
        /// KawaNav's own navigation while it runs, else nil.
        public var nav: Nav?
        /// The next bend, when bends go on the dash: its turn id and the metres to it.
        public var bend: (turn: Int, metres: Double)?

        public init(nav: Nav? = nil, bend: (turn: Int, metres: Double)? = nil) {
            self.nav = nav
            self.bend = bend
        }
    }

    /// The frame for the dash this second, or nil for nothing (the dash is then cleared).
    public static func decide(_ input: Inputs) -> Output? {
        guard let nav = input.nav else {
            // free ride: the bends of the road ahead
            return input.bend.map { Output(turn: $0.turn, distanceM: roundDistance($0.metres), source: "Curve") }
        }
        if nav.turn == KawaProtocol.turnNone { return nil }
        if nav.arrived {
            return Output(turn: KawaProtocol.turnDestination, distanceM: 0, source: "Nav")
        }
        // a bend on the way to the maneuver, clearly before it
        if let bend = input.bend, bend.metres <= navBendShowM, bend.metres <= nav.distanceM - navBendBeforeManeuverM {
            return Output(turn: bend.turn, distanceM: roundDistance(bend.metres), source: "Curve")
        }
        return Output(turn: nav.turn, distanceM: roundDistance(nav.distanceM), source: "Nav")
    }

    /// Same rounding Rideology applies: 10 m steps from 10 m on.
    public static func roundDistance(_ m: Double) -> Int {
        m >= 10 ? Int((m / 10).rounded()) * 10 : Int(m.rounded())
    }
}

/// The phone's battery percentage for the dash icon: keeps the last plausible reading. A reading of 0
/// or less, or one that dropped more than a battery can in seconds, would reach the dash as a low
/// battery and flash its warning icon. A port of `PhoneBattery.java`.
public struct PhoneBattery {
    /// A drop larger than this between two readings seconds apart is not a battery.
    public static let maxDrop = 20
    /// A reading only counts as a drop when the previous one was this recent.
    public static let recent: TimeInterval = 15

    public private(set) var percent: Int?
    private var at: TimeInterval = -.infinity

    public init() {}

    /// Takes one reading; true when it was plausible and is now the value to show.
    @discardableResult
    public mutating func accept(_ reading: Int, now: TimeInterval) -> Bool {
        if reading <= 0 || reading > 100 { return false }
        if let percent, now - at <= PhoneBattery.recent, reading < percent - PhoneBattery.maxDrop { return false }
        percent = reading
        at = now
        return true
    }
}
