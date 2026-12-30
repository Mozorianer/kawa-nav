import Foundation

/// When a maneuver is spoken: once early, with its distance, and once right before it. How early
/// grows with the speed, as in the Android app's `Navigator.java`: 250 m are a long way in a town and
/// seven seconds on a motorway.
public struct Announcer {
    public enum Call: Equatable {
        /// "In 300 metres: turn right".
        case ahead(metres: Int)
        /// "Turn right".
        case now
    }

    /// Seconds of riding before the maneuver, and the least distance, for each of the two.
    static let aheadS = 15.0, aheadM = 250.0
    static let nowS = 4.0, nowM = 40.0

    private var at: Double?
    /// The rider knows what comes: `now` can be short.
    public private(set) var saidAhead = false
    private var mentioned: Double?
    private var saidNow = false

    public init() {}

    /// The maneuver at `at` was said along with the one before it ("then turn left").
    public mutating func mention(at: Double) { mentioned = at }

    /// What to say about the maneuver at `at` (metres from the route's start), `distance` metres away,
    /// at `speed` m/s; nil for nothing.
    public mutating func call(at: Double, distance: Double, speed: Double) -> Call? {
        if self.at != at {
            self.at = at
            saidAhead = at == mentioned
            saidNow = false
        }
        let v = max(0, speed)
        let near = max(Announcer.nowM, v * Announcer.nowS)
        if distance <= near {
            if saidNow { return nil }
            saidNow = true
            return .now
        }
        // not when the second one would follow on its heels
        if !saidAhead && distance <= max(Announcer.aheadM, v * Announcer.aheadS) && distance > near * 1.5 {
            saidAhead = true
            return .ahead(metres: max(50, Int((distance / 50).rounded()) * 50))
        }
        return nil
    }
}
