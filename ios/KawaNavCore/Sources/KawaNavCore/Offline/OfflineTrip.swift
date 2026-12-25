import Foundation

/// Round trips on the offline roads, a port of `RoundTrip.java`: the corners of a shape are put on winding
/// roads nearby, the router joins them without riding a road twice, stubs to a corner are cut away and the
/// shape is scaled until the length fits. Of several such trips the best one is taken.
extension OfflineDirections {

    /// Another cost for roads ridden already on this trip.
    static let reuse = 4.0
    static let tripTolerance = 0.12

    /// Nil when no roads lead round. Throws `CancellationError`. The tries run side by side: `progress` comes
    /// from any of their threads.
    public func trip(_ r: RoundTrip.Request, avoidTolls: Bool = false, avoidMotorways: Bool = false,
                     progress: @escaping (Double) -> Void = { _ in }) throws -> LineRoute? {
        var profile = RouteProfile(r.roads == .winding ? .extraCurvy : r.roads == .mixed ? .curvy : .fastest)
        profile.avoidTolls = avoidTolls
        profile.avoidMotorways = avoidMotorways || r.roads != .quick
        let tries = 8, lock = NSLock()
        var done = 0, stopped = false, routes = [(route: OfflineRoute, score: Double)?](repeating: nil, count: tries)
        // only the thread that called knows the task: it tells the others
        let cancelled = { () -> Bool in
            if Task.isCancelled { lock.withLock { stopped = true } }
            return lock.withLock { stopped }
        }
        progress(0)
        DispatchQueue.concurrentPerform(iterations: tries) { n in
            var one = r
            one.seed = r.seed &* 31 &+ UInt64(n)
            let route = try? self.trip(one, profile, Router(self.graph, cancelled: cancelled), cancelled)
            let result = route.map { (route: $0, score: self.score($0, r)) }
            lock.withLock {
                routes[n] = result
                done += 1
                progress(Double(done) / Double(tries))
            }
        }
        if cancelled() { throw CancellationError() }
        var best: (route: OfflineRoute, score: Double)?
        for x in routes { if let x, x.score > best?.score ?? -.infinity { best = x } }
        guard let route = best?.route else { return nil }
        let steps = self.steps(route, leftHandTraffic: r.leftHandTraffic, arrival: "")
        return LineRoute(legs: [.init(.init(steps: steps, seconds: route.time, leftHandTraffic: r.leftHandTraffic))], within: 1).withoutSpurs()
    }

    private func trip(_ r: RoundTrip.Request, _ profile: RouteProfile, _ router: Router,
                      _ cancelled: () -> Bool) throws -> OfflineRoute? {
        var random = RoundTrip.Random(state: r.seed &* 7919 &+ 17)
        let heading = r.heading.map { $0 + random.within(20) } ?? random.within(180)
        let jitter = (0..<RoundTrip.corners(r)).map { _ in (angle: random.within(10), radius: 1 + random.within(0.12)) }
        var factor = RoundTrip.roadFactor, best: OfflineRoute?
        for _ in 0..<6 {
            if cancelled() { throw CancellationError() }
            let corners = RoundTrip.layOut(r.start, perimeter: r.lengthM / factor, heading: heading, jitter: jitter)
            let stops = corners.compactMap { onRoad($0, profile, router) }
            guard !stops.isEmpty, let route = try withoutStubs([r.start] + stops + [r.start], profile, router, r) else {
                factor *= 1.25 // a smaller shape may reach roads
                continue
            }
            if best.map({ abs(route.length - r.lengthM) < abs($0.length - r.lengthM) }) ?? true { best = route }
            let ratio = route.length / r.lengthM
            if abs(ratio - 1) <= OfflineDirections.tripTolerance { break }
            factor *= max(0.5, min(2, ratio))
        }
        return best
    }

    /// A road near the corner: a winding one, else an ordinary one outside a town, else any.
    private func onRoad(_ p: Coordinate, _ profile: RouteProfile, _ router: Router) -> Coordinate? {
        let plain = { (f: RouteGraph.Flags) in
            RouteProfile.usable(f) && !f.isMotorway && !f.isLink && f.roadClass != RouteGraph.residential
                && f.roadClass != RouteGraph.livingStreet && !f.isUrban && f.surface < 2 && f.access == 0
        }
        if profile.kind != .fastest {
            for level in [2, 1] {
                if let s = graph.nearest(p, within: 3000, { _, f in f.curvy >= level && plain(f) }) { return s.position }
            }
        }
        return (graph.nearest(p, within: 4000) { _, f in plain(f) } ?? router.snap(p, within: 6000))?.position
    }

    /// Where the route rides out to a stop and back on the same road, the stop moves to where the two part.
    private func withoutStubs(_ stops: [Coordinate], _ profile: RouteProfile, _ router: Router, _ r: RoundTrip.Request) throws -> OfflineRoute? {
        var stops = stops, route: OfflineRoute?
        for _ in 0..<3 {
            var request = Router.Request(points: stops, profile: profile)
            request.reusePenalty = OfflineDirections.reuse
            request.leftHandTraffic = r.leftHandTraffic
            do { route = try router.route(request) } catch is Router.Failure { return route }
            guard let now = route else { return nil }
            var moved = false
            for (i, via) in now.vias.dropLast().enumerated() {
                // the states before and after the stop, as long as they are the same roads
                var back = via - 1, ahead = via, metres = 0.0
                // the stop lies inside a road: its two parts are the first pair
                while back >= 0 && ahead < now.states.count && now.states[back] >> 1 == now.states[ahead] >> 1
                        && now.states[back] != now.states[ahead] {
                    metres += graph.length(now.states[back] >> 1)
                    back -= 1
                    ahead += 1
                }
                guard back < via - 1, back >= 0, metres > 150 else { continue }
                // a little before that junction, on the way there
                let s = now.states[back], points = Ruler(graph.points(s))
                stops[i + 1] = points.point(max(0, points.length - 5))
                moved = true
            }
            if !moved { break }
        }
        return route
    }

    /// Bends, the wished length, no road twice, no gravel.
    private func score(_ route: OfflineRoute, _ r: RoundTrip.Request) -> Double {
        var seen = Set<Int>(), again = 0.0, unpaved = 0.0, urban = 0.0
        for s in route.states {
            let e = s >> 1, len = graph.length(e), f = graph.flags(e)
            if !seen.insert(e).inserted { again += len }
            if f.surface >= 2 { unpaved += len }
            if f.isUrban { urban += len }
        }
        let total = max(1, route.length), off = abs(total / r.lengthM - 1)
        let weight = r.roads == .winding ? 1.0 : r.roads == .mixed ? 0.5 : 0
        let bends = (route.byLevel[1] * 0.4 + route.byLevel[2] * 0.8 + route.byLevel[3]) / total
        return weight * bends - 0.5 * urban / total - 1.5 * again / total - 4 * unpaved / total
            - 5 * max(0, off - OfflineDirections.tripTolerance)
    }
}
