import Foundation

/// Round trips on the offline roads, and trips through places the rider chose (`TripStops`), a port of `RoundTrip.java`: the corners of a shape are put on winding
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
        profile.avoidRough = r.avoidRough
        profile.avoidObstacles = r.avoidObstacles
        profile.avoidMotorways = avoidMotorways || r.roads != .quick
        // once for all the tries, for all the land a trip of this length can reach
        let reach = r.end == nil ? r.lengthM / 4 : (r.extraM ?? 0) / 2, dLat = reach / 111_195, dLon = dLat / max(0.1, cos(r.start.latitude * .pi / 180))
        let area = r.anchors.flatMap { a in
            [-1.0, 1].map { Coordinate(latitude: a.latitude + $0 * dLat, longitude: a.longitude + $0 * dLon) }
        }
        let obstacles = r.avoidObstacles ? graph.obstacles(around: area) : [:]
        var wish: Double? = r.lengthM, direct: OfflineRoute?
        if !r.isPlain {
            // the direct way tells whether all places have a road, and how long the detour gets
            var quick = profile
            quick.kind = .fastest
            var request = Router.Request(points: r.anchors, profile: quick)
            request.leftHandTraffic = r.leftHandTraffic
            request.obstacles = obstacles
            do { direct = try Router(graph).route(request) } catch is Router.Failure { return nil }
            wish = r.wish(direct: direct?.length ?? 0)
        }
        let far = !r.isPlain && RoundTrip.straight(r.anchors) > 150_000
        let tries = wish == nil ? 1 : far ? 4 : 8, lock = NSLock()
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
            let router = Router(self.graph, cancelled: cancelled)
            let found = r.isPlain ? (try? self.trip(one, profile, router, obstacles, cancelled)).map { (route: $0, length: $0.length) }
                : try? self.trip(through: r.anchors, one, wish, profile, router, obstacles, cancelled)
            let result = found.map { (route: $0.route, score: self.score($0.route, r, $0.length, wish, obstacles)) }
            lock.withLock {
                routes[n] = result
                done += 1
                progress(Double(done) / Double(tries))
            }
        }
        if cancelled() { throw CancellationError() }
        var best: (route: OfflineRoute, score: Double)?
        for x in routes { if let x, x.score > best?.score ?? -.infinity { best = x } }
        guard let route = best?.route ?? direct else { return nil }
        let steps = self.steps(route, leftHandTraffic: r.leftHandTraffic, arrival: "")
        return LineRoute(legs: [.init(.init(steps: steps, seconds: route.time, leftHandTraffic: r.leftHandTraffic))], within: 1)
            .withoutSpurs(keeping: r.vias)
    }

    private func trip(_ r: RoundTrip.Request, _ profile: RouteProfile, _ router: Router,
                      _ obstacles: [Int: Double], _ cancelled: () -> Bool) throws -> OfflineRoute? {
        var random = RoundTrip.Random(state: r.seed &* 7919 &+ 17)
        let heading = r.heading.map { $0 + random.within(20) } ?? random.within(180)
        let jitter = (0..<RoundTrip.corners(r)).map { _ in (angle: random.within(10), radius: 1 + random.within(0.12)) }
        var factor = RoundTrip.roadFactor, best: OfflineRoute?
        for _ in 0..<6 {
            if cancelled() { throw CancellationError() }
            let corners = RoundTrip.layOut(r.start, perimeter: r.lengthM / factor, heading: heading, jitter: jitter)
            let stops = corners.compactMap { onRoad($0, profile, router) }
            guard !stops.isEmpty, let route = try withoutStubs(([r.start] + stops + [r.start]).map { .init(at: $0, fixed: false) }, profile, router, obstacles, r) else {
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

    /// Through the places, longer by corners beside the way where the wish asks for it; with the length it has
    /// once the ways out and back to such corners are cut away.
    private func trip(through anchors: [Coordinate], _ r: RoundTrip.Request, _ wish: Double?, _ profile: RouteProfile, _ router: Router,
                      _ obstacles: [Int: Double], _ cancelled: () -> Bool) throws -> (route: OfflineRoute, length: Double)? {
        var profile = profile, best: (route: OfflineRoute, length: Double)?
        let random = RoundTrip.Random(state: r.seed &* 7919 &+ 17)
        var aim = RoundTrip.Aim(least: RoundTrip.straight(anchors), wish: wish ?? 0)
        for _ in 0..<7 {
            if cancelled() { throw CancellationError() }
            let stops = RoundTrip.layOut(anchors, closed: r.end == nil, metres: aim.metres, random: random).compactMap { s in
                s.fixed ? s : onRoad(s.at, profile, router).map { RoundTrip.Stop(at: $0, fixed: false) }
            }
            let corners = stops.contains { !$0.fixed }
            let milder = RouteProfile.Kind(rawValue: profile.kind.rawValue - 1)
            guard let route = try withoutStubs(stops, profile, router, obstacles, r) else {
                // too far for the search on winding roads, or a corner without a way
                if corners { aim.nearer() } else if let milder { profile.kind = milder } else { break }
                continue
            }
            guard let wish else { return (route, route.length) }
            let length = corners ? LineRoute(line: route.path).withoutSpurs(keeping: r.vias).length : route.length
            if best.map({ abs(length - wish) < abs($0.length - wish) }) ?? true { best = (route, length) }
            if abs(length - wish) <= r.toleranceM { break }
            if !corners && length > wish {
                guard let milder else { break }
                profile.kind = milder
                aim.forget()
            } else {
                aim.got(length, wish: wish)
            }
        }
        return best
    }

    /// A road near the corner: a winding one, else an ordinary one outside a town, else any.
    private func onRoad(_ p: Coordinate, _ profile: RouteProfile, _ router: Router) -> Coordinate? {
        let plain = { (f: RouteGraph.Flags) in
            RouteProfile.usable(f) && !f.isMotorway && !f.isLink && f.roadClass != RouteGraph.residential
                && f.roadClass != RouteGraph.livingStreet && !f.isUrban && f.surface < 2 && f.access == 0
                && !(profile.avoidRough && (f.hasCobbles || f.surface == 1))
        }
        if profile.kind != .fastest {
            for level in [2, 1] {
                if let s = graph.nearest(p, within: 3000, { _, f in f.curvy >= level && plain(f) }) { return s.position }
            }
        }
        return (graph.nearest(p, within: 4000) { _, f in plain(f) } ?? router.snap(p, within: 6000))?.position
    }

    /// Where the route rides out to a stop and back on the same road, the stop moves to where the two part.
    private func withoutStubs(_ stops: [RoundTrip.Stop], _ profile: RouteProfile, _ router: Router,
                              _ obstacles: [Int: Double], _ r: RoundTrip.Request) throws -> OfflineRoute? {
        var stops = stops, route: OfflineRoute?
        for _ in 0..<3 {
            var request = Router.Request(points: stops.map(\.at), profile: profile)
            request.obstacles = obstacles
            request.reusePenalty = OfflineDirections.reuse
            request.leftHandTraffic = r.leftHandTraffic
            do { route = try router.route(request) } catch is Router.Failure { return route }
            guard let now = route else { return nil }
            var moved = false
            for (i, via) in now.vias.dropLast().enumerated() where !stops[i + 1].fixed {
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
                stops[i + 1].at = points.point(max(0, points.length - 5))
                moved = true
            }
            if !moved { break }
        }
        return route
    }

    /// Bends, the wished length, no road twice, no gravel.
    private func score(_ route: OfflineRoute, _ r: RoundTrip.Request, _ length: Double, _ wish: Double?,
                       _ obstacles: [Int: Double]) -> Double {
        var seen = Set<Int>(), again = 0.0, unpaved = 0.0, rough = 0.0, bother = 0.0, urban = 0.0
        for s in route.states {
            let e = s >> 1, len = graph.length(e), f = graph.flags(e)
            if !seen.insert(e).inserted { again += len }
            if f.surface >= 2 { unpaved += len }
            if r.avoidRough && (f.hasCobbles || f.surface == 1) { rough += len }
            if !obstacles.isEmpty { bother += obstacles[e] ?? 0 }
            if f.isUrban { urban += len }
        }
        let total = max(1, route.length)
        let weight = r.roads == .winding ? 1.0 : r.roads == .mixed ? 0.5 : 0
        let bends = (route.byLevel[1] * 0.4 + route.byLevel[2] * 0.8 + route.byLevel[3]) / total
        return weight * bends - 0.5 * urban / total - 1.5 * again / total - 4 * (unpaved + rough) / total - 8 * bother / max(1, route.time)
            - 5 * r.excess(length, wish: wish)
    }
}
