import Foundation

/// The highest values of a session, for the track display. Lean angles are kept per side: negative
/// is to the left, as the bike sends them.
public struct LivePeaks: Equatable {
    public private(set) var speedKmh: Double?
    public private(set) var rpm: Int?
    public private(set) var leanLeftDeg: Double?
    public private(set) var leanRightDeg: Double?

    public init() {}

    public mutating func add(speedKmh speed: Double?, rpm turns: Int?, leanDeg lean: Double?) {
        if let speed, speed.isFinite { speedKmh = max(speedKmh ?? 0, speed) }
        if let turns { rpm = max(rpm ?? 0, turns) }
        if let lean, lean.isFinite {
            if lean < 0 { leanLeftDeg = max(leanLeftDeg ?? 0, -lean) }
            if lean > 0 { leanRightDeg = max(leanRightDeg ?? 0, lean) }
        }
    }
}
