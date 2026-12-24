import Foundation

/// When a ride starts, waits and ends without the rider touching the phone. The thresholds are those of
/// the Android app (`RideRecorder.java`, `RideEnd.java`):
///
/// - It starts once the bike is connected and has been moving for a few seconds. Warming up the engine
///   in the garage is no ride.
/// - The ignition going off cuts the link. Standing, that is a stop: the ride waits as long as the rider
///   chose, so that filling up or a coffee stays in the same ride. Moving, the link only dropped out:
///   the ride goes on with the phone's position and gives the bike a few minutes to come back.
/// - A ride the rider stopped by hand does not start again by itself until the bike has been off.
///
/// iOS may suspend the app while the ride waits. No timer is needed for that: the next `step`, however
/// much later, sees how long the bike was gone and ends the old ride where it was before it starts a new one.
public struct AutoRide {
    public enum State: Equatable {
        case idle, recording
        /// The bike is off, or out of reach; the ride may still go on.
        case waiting
    }

    public enum Event: Equatable {
        case start, wait, resume
        /// The ride is over, since the last recorded second.
        case finish
    }

    /// The bike moves from this speed on, and has to for this long.
    public static let movingKmh = 5.0
    public static let startAfterS = 10.0
    /// A link lost while moving: how long the bike has to come back.
    public static let dropoutS = 300.0
    /// What the rider can choose for a stop, in minutes; the default covers a fuel stop.
    public static let stopChoices = [0, 5, 15, 30]
    public static let defaultStop = 15
    /// "At once" still allows for the engine being restarted.
    static let atOnceS = 20.0

    public private(set) var state = State.idle
    /// True once the link dropped while riding: the phone's position carries the ride on.
    public private(set) var droppedWhileMoving = false

    private var movingSince: Double?
    private var linkedAt: Double?
    private var lastKmh = 0.0
    private var stoppedByHand = false

    public init() {}

    /// Takes over a ride that was open when iOS ended the app.
    public init(openRideLastSeen at: Double, kmh: Double) {
        state = .waiting
        linkedAt = at
        lastKmh = kmh
        droppedWhileMoving = kmh >= AutoRide.movingKmh
    }

    /// One look at the bike, about once a second.
    ///
    /// - Parameters:
    ///   - now: seconds, wall clock (it goes on while the app is suspended)
    ///   - linked: the bike is connected and talking, so its ignition is on
    ///   - kmh: the bike's speed, else the phone's, nil without either
    ///   - auto: rides may start by themselves
    public mutating func step(now: Double, linked: Bool, kmh: Double?, auto: Bool, stopMinutes: Int) -> [Event] {
        var events: [Event] = []
        if state != .idle, let seen = linkedAt, now - seen >= limit(stopMinutes) {
            end()
            events.append(.finish)
        }
        switch state {
        case .idle:
            if !linked { stoppedByHand = false }
            guard auto, linked, !stoppedByHand, let kmh, kmh >= AutoRide.movingKmh else {
                movingSince = nil
                break
            }
            let since = movingSince ?? now
            movingSince = since
            if now - since >= AutoRide.startAfterS {
                begin()
                events.append(.start)
            }
        case .recording:
            // a ride started by hand without a bike has never been linked: only the rider ends it
            if !linked, linkedAt != nil {
                state = .waiting
                droppedWhileMoving = lastKmh >= AutoRide.movingKmh
                events.append(.wait)
            }
        case .waiting:
            if linked {
                state = .recording
                droppedWhileMoving = false
                events.append(.resume)
            }
        }
        if linked && state != .idle {
            linkedAt = now
            lastKmh = kmh ?? 0
        }
        return events
    }

    public mutating func startByHand() {
        guard state == .idle else { return }
        begin()
    }

    public mutating func stopByHand() {
        end()
        stoppedByHand = true
    }

    private mutating func begin() {
        state = .recording
        linkedAt = nil
        lastKmh = 0
        droppedWhileMoving = false
        movingSince = nil
        stoppedByHand = false
    }

    private mutating func end() {
        state = .idle
        linkedAt = nil
        movingSince = nil
        droppedWhileMoving = false
    }

    private func limit(_ stopMinutes: Int) -> Double {
        let chosen = max(AutoRide.atOnceS, Double(stopMinutes) * 60)
        return lastKmh >= AutoRide.movingKmh ? max(chosen, AutoRide.dropoutS) : chosen
    }
}
