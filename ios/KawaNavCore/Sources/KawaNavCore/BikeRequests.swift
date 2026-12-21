import Foundation

/// What `BikeRequests` needs from the link and the clock.
public protocol BikeRequestsIo: AnyObject {
    /// Writes the frame to the meter; false if it could not be queued (not connected).
    func send(_ frame: [UInt8], label: String) -> Bool
    /// A clock that only has to count seconds.
    func now() -> TimeInterval
    /// Runs `work` after `delay`; the returned closure cancels it.
    func schedule(after delay: TimeInterval, _ work: @escaping () -> Void) -> () -> Void
    func log(_ line: String)
}

/// Requests to the meter, one at a time, the way Rideology sends them: a gap between requests, wait
/// for the answer (a frame of the same type or an ACK naming the request), retry after a timeout,
/// give up after a few tries. A port of `BikeRequests.java`. Time and scheduling come from `Io`, so
/// this runs in tests; call it from one thread only (the app uses the main one).
public final class BikeRequests {

    /// What a request expects back.
    public enum Expect {
        case dataOrAck, ackOnly, anyAck, nothing
    }

    /// The rider's own action, the connect sequence, background polling.
    public enum Priority: Int {
        case user = 0, startup = 1, poll = 2
    }

    public static let gap: TimeInterval = 0.2
    public static let timeout: TimeInterval = 3
    public static let maxTries = 3

    public typealias Io = BikeRequestsIo

    /// Called when a request was answered (ok; result = the ACK's result, 0 for a data answer) or
    /// given up (not ok, result −1).
    public typealias Done = (_ request: Request, _ ok: Bool, _ result: Int) -> Void

    public final class Request {
        public let frame: [UInt8]
        public let label: String
        public let expect: Expect
        public let priority: Priority
        let done: Done?
        var tries = 0

        public init(frame: [UInt8], label: String, expect: Expect, priority: Priority, done: Done? = nil) {
            self.frame = frame
            self.label = label
            self.expect = expect
            self.priority = priority
            self.done = done
        }

        public var id: Int { Int(frame[0]) }

        /// This frame from the meter answers the request.
        func answered(by v: [UInt8]) -> Bool {
            guard let first = v.first else { return false }
            let type = Int(first)
            let isAck = type == BikeFrames.ack && v.count > 3
            let cmd = isAck ? Int(v[3]) : -1
            switch expect {
            case .dataOrAck: return type == id || cmd == id
            // the 0x08 meter init has been acknowledged as 0x08 and as 0x13 (meter indication)
            case .ackOnly: return cmd == id || (id == BikeFrames.meterInit && cmd == 0x13)
            case .anyAck: return isAck
            case .nothing: return false
            }
        }
    }

    private weak var io: Io?
    private var queue: [Request] = []
    private var unsupportedIds = Set<Int>()
    private var pending: Request?
    private var lastSentAt: TimeInterval = -BikeRequests.gap
    private var cancelPump: (() -> Void)?
    private var cancelTimeout: (() -> Void)?

    public init(io: Io) {
        self.io = io
    }

    /// Queues a request behind those of the same or a higher priority.
    public func submit(_ r: Request) {
        var i = 0
        while i < queue.count && queue[i].priority.rawValue <= r.priority.rawValue { i += 1 }
        queue.insert(r, at: i)
        pump()
    }

    /// Queues the request unless one of the same frame type is already waiting or running.
    @discardableResult
    public func submitIfIdle(_ r: Request) -> Bool {
        if pending?.id == r.id || queue.contains(where: { $0.id == r.id }) { return false }
        submit(r)
        return true
    }

    /// The meter rejected this frame type (ACK result 01) since the last `clear()`.
    public func unsupported(_ id: Int) -> Bool {
        unsupportedIds.contains(id)
    }

    public var idle: Bool { pending == nil && queue.isEmpty }

    /// Drops everything, e.g. when the link is lost. Requests in the queue are not reported as done.
    public func clear() {
        cancelPump?()
        cancelPump = nil
        cancelTimeout?()
        cancelTimeout = nil
        queue.removeAll()
        pending = nil
        unsupportedIds.removeAll()
        lastSentAt = -BikeRequests.gap
    }

    /// A frame from the meter: completes the running request if it answers it.
    public func onFrame(_ v: [UInt8]) {
        // the Z900 answers the 0x1E read with an ACK result 01 and then sends the frame all the same:
        // a type whose frame arrives is not unsupported, whatever its ACK said
        let type = v.first.map { Int($0) } ?? -1
        if type != BikeFrames.ack && unsupportedIds.remove(type) != nil {
            io?.log("Bike: \(BikeFrames.name(type)) answered after its ACK said 01")
        }
        guard let r = pending, r.answered(by: v) else { return }
        let result = type == BikeFrames.ack && v.count > 4 ? Int(v[4]) : 0
        if result == 1 {
            unsupportedIds.insert(r.id)
            io?.log("Bike: \(r.label) not supported (rejected)")
        }
        finish(r, ok: true, result: result)
    }

    private func pump() {
        guard let io, pending == nil, !queue.isEmpty else { return }
        let wait = lastSentAt + BikeRequests.gap - io.now()
        if wait > 0 {
            cancelPump?()
            cancelPump = io.schedule(after: wait) { [weak self] in self?.pump() }
            return
        }
        let r = queue.removeFirst()
        r.tries += 1
        lastSentAt = io.now()
        if !io.send(r.frame, label: r.label) {
            finish(r, ok: false, result: -1)
            return
        }
        if r.expect == .nothing {
            finish(r, ok: true, result: 0)
            return
        }
        pending = r
        cancelTimeout = io.schedule(after: BikeRequests.timeout) { [weak self] in self?.onTimeout() }
    }

    private func onTimeout() {
        guard let r = pending else { return }
        pending = nil
        cancelTimeout = nil
        if r.tries < BikeRequests.maxTries {
            queue.insert(r, at: 0) // try again right away, ahead of the rest
            pump()
        } else {
            io?.log("Bike: no answer to \(r.label) after \(BikeRequests.maxTries) tries")
            finish(r, ok: false, result: -1)
        }
    }

    private func finish(_ r: Request, ok: Bool, result: Int) {
        if pending === r {
            pending = nil
            cancelTimeout?()
            cancelTimeout = nil
        }
        r.done?(r, ok, result)
        pump()
    }
}
