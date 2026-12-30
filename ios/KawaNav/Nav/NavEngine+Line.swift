import Foundation
import KawaNavCore
import MapKit

/// Routes from files: imported, their turns looked up piece by piece, and ridden as they are. Leaving
/// one leads back to it instead of planning a quicker way to its end.
extension NavEngine {

    func importGpx(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        let data = try? Data(contentsOf: url)
        if scoped { url.stopAccessingSecurityScopedResource() }
        // iOS puts a copy into the app's inbox for "Open with KawaNav"
        if url.path.contains("/Inbox/") { try? FileManager.default.removeItem(at: url) }
        guard let data, let file = GpxFile(data, fallbackName: url.deletingPathExtension().lastPathComponent) else {
            fail(String(localized: "This file holds no route."))
            return
        }
        switch file.content {
        case .line(let line):
            add(name: file.name, line: line)
        case .places(let places):
            guard consent || offline(all: places) != nil else {
                fail(String(localized: "This file holds places only. To connect them KawaNav needs an offline map of the region, or Apple Maps, which you can allow in the settings."))
                return
            }
            connect(places, name: file.name)
        }
    }

    private func add(name: String, line: [Coordinate]) {
        let route = SavedRoute(id: UUID().uuidString, name: name, created: Date(), line: LineRoute(line: line))
        guard route.line.length > 100 else {
            fail(String(localized: "This file holds no route."))
            return
        }
        store(route)
        // a ride going on is not taken away
        if phase != .navigating { open(route) }
    }

    /// Places without the road between them: the way from each to the next.
    private func connect(_ places: [Coordinate], name: String) {
        checking?.cancel()
        checking = Task { @MainActor [weak self] in
            var line: [Coordinate] = []
            for (a, b) in zip(places, places.dropFirst()) {
                guard case .ways(let ways)? = await self?.ask(a, b, asLine: true), let way = ways.first, !Task.isCancelled else {
                    self?.fail(String(localized: "No route found"))
                    return
                }
                line += way.path
            }
            self?.add(name: name, line: line)
        }
    }

    // MARK: the turns

    /// Looks the open pieces of the route up, one after the other. Without the network it stops; opening
    /// the route again goes on.
    func check() {
        checking?.cancel()
        guard let id = following?.id, following?.line.open.isEmpty == false else { return }
        checking = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, let route = self.following, route.id == id,
                  let leg = route.line.open.first {
                let (a, b) = route.line.ends(of: leg)
                let answer = await self.ask(a, b, asLine: true)
                var fast = false
                guard !Task.isCancelled, var now = self.following, now.id == id else { return }
                switch answer {
                case .ways(let ways):
                    now.line.apply(ways[0].steps, seconds: ways[0].seconds, leftHandTraffic: self.leftHandTraffic)
                    fast = ways[0].offline
                case .none: now.line.giveUp()
                case .offline: return
                }
                self.following = now
                if now.line.open.isEmpty {
                    if self.isSaved(now) { self.store(now) }
                    self.turnsKnown()
                } else if !fast {
                    try? await Task.sleep(for: .seconds(1.2)) // Apple answers about fifty a minute
                }
            }
        }
    }

    // MARK: round trips

    /// The places of a trip with their names, nil: the rider's position; without an end it is a round trip.
    struct TripPlaces: Equatable {
        var start: SavedPlace?
        var stops: [SavedPlace] = []
        var end: SavedPlace?
    }

    /// Plans a trip and shows it. It is kept when it is ridden or saved, not before.
    func plan(_ trip: RoundTrip.Request, places: TripPlaces = TripPlaces()) {
        guard phase != .navigating else { return }
        stop()
        phase = .planning
        planningTrip = true
        startLocating()
        var wish = trip
        wish.avoidRough = avoidRough
        wish.avoidObstacles = avoidObstacles
        wish.leftHandTraffic = NavEngine.drivesLeft(nil)
        let trip = wish
        checking = Task { @MainActor [weak self] in
            var line: LineRoute?, offline = false
            // on the phone's own roads when there are some around the start, else on Apple's
            let own = self?.offline(all: [trip.start] + trip.vias + (trip.end.map { [$0] } ?? [])), tolls = self?.avoidTolls ?? false, motorways = self?.avoidHighways ?? false
            if let own { line = try? await NavEngine.beside { try own.trip(trip, avoidTolls: tolls, avoidMotorways: motorways) } }
            let isOwn = line != nil
            if line == nil && !Task.isCancelled {
                do {
                    line = try await RoundTrip.plan(trip) { a, b in try await self?.ways(a, b, for: trip) ?? [] }
                } catch { offline = true }
            }
            guard let self, !Task.isCancelled else { return }
            self.planningTrip = false
            self.phase = .idle
            guard let line else {
                self.fail(offline ? self.noWay
                                  : trip.vias.isEmpty && trip.end == nil
                                  ? String(localized: "No round trip found here. Try another length or direction.")
                                  : String(localized: "No route through all these places. Is each of them on a road?"))
                self.restIfIdle()
                return
            }
            let km = Format.distance(line.length)
            let title: String
            if let end = places.end {
                title = places.start.map { "\($0.name) – \(end.name)" } ?? end.name
            } else {
                // after its places, else after its start
                let names = places.stops.isEmpty ? places.start?.name : places.stops.prefix(3).map(\.name).joined(separator: ", ")
                title = names.map { String(localized: "Round trip \(km), \($0)") } ?? String(localized: "Round trip \(km)")
            }
            var route = SavedRoute(id: UUID().uuidString, name: title, created: Date(), line: line)
            if !places.stops.isEmpty { route.stops = places.stops }
            self.open(route)
            self.isOffline = isOwn
            self.trip = trip
            self.tripPlaces = places
        }
    }

    /// The same wish, another trip.
    func anotherTrip() {
        guard var next = trip else { return }
        next.seed &+= 1
        plan(next, places: tripPlaces)
    }

    private struct Offline: Error {}

    @MainActor
    private func ways(_ a: Coordinate, _ b: Coordinate, for trip: RoundTrip.Request) async throws -> [RoundTrip.Way] {
        try Task.checkCancellation()
        let r = request(from: a, to: b, asLine: false)
        r.requestsAlternateRoutes = trip.roads != .quick
        if trip.roads != .quick { r.highwayPreference = .avoid }
        switch await ask(r) {
        case .ways(let ways):
            return ways.map { .init(steps: $0.steps, seconds: $0.seconds, leftHandTraffic: trip.leftHandTraffic) }
        case .none: return []
        case .offline: throw Offline()
        }
    }

    // MARK: changing a route

    func isSaved(_ route: SavedRoute) -> Bool { routes.contains { $0.id == route.id } }

    /// Keeps the route shown, a round trip just planned.
    func saveShown() {
        if let following, !isSaved(following) { store(following) }
    }

    func rename(_ route: SavedRoute, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        var r = route
        r.name = name
        change(r)
    }

    /// Stores a changed route; the one shown is shown anew.
    func change(_ route: SavedRoute) {
        if isSaved(route) || following?.id != route.id { store(route) }
        guard following?.id == route.id, phase == .preview else { return }
        let (trip, places) = (self.trip, tripPlaces)
        open(route)
        (self.trip, tripPlaces) = (trip, places)
    }

    /// The ways from stop to stop for a changed piece of a route, nil when no road goes there.
    @MainActor
    func ways(along stops: [Coordinate]) async -> [RoundTrip.Way]? {
        var ways: [RoundTrip.Way] = []
        for (a, b) in zip(stops, stops.dropFirst()) {
            guard case .ways(let answer) = await ask(a, b, asLine: true) else { return nil }
            ways.append(.init(steps: answer[0].steps, seconds: answer[0].seconds,
                              leftHandTraffic: leftHandTraffic))
        }
        return ways
    }

    // MARK: demo

    static let demoPlaces = TripPlaces(
        stops: [SavedPlace(name: "Kesselberg", detail: "Kochel am See", latitude: 47.6093, longitude: 11.3407, country: "DE"),
                SavedPlace(name: "Sylvensteinsee", detail: "Lenggries", latitude: 47.5807, longitude: 11.5461, country: "DE")],
        end: SavedPlace(name: "Tegernsee", detail: "Bayern", latitude: 47.7100, longitude: 11.7560, country: "DE"))

    /// With `-demoNav trip`: a round trip, `stops`: one through two places, `detour`: a longer way to a place. With `place`, `gpx` or `ride`: a route in the Alps from the simulator's position, taken as
    /// Apple gives it, turned into an imported one, or that one ridden; `go`: on the way to its first real turn, `limit`: to a lower speed limit. `-demoTo "name,lat,lon"` sets where it
    /// goes. For screenshots.
    func demo() {
        guard BikeSession.demo, let what = UserDefaults.standard.string(forKey: "demoNav") else { return }
        consent = true
        startLocating()
        Task { @MainActor in
            while location == nil { try? await Task.sleep(for: .seconds(0.5)) }
            if what == "free" {
                rideFree()
                return
            }
            if what == "trip" || what == "stops" || what == "detour", let here = location {
                var trip = RoundTrip.Request(start: NavEngine.core(here.coordinate), lengthM: 80_000), places = TripPlaces()
                if what != "trip" {
                    trip.lengthM = 130_000
                    places = NavEngine.demoPlaces
                    if what == "stops" { places.end = nil } else { places.stops = [places.stops[0]] }
                    trip.vias = places.stops.map { NavEngine.core($0.coordinate) }
                    trip.end = places.end.map { NavEngine.core($0.coordinate) }
                    trip.extraM = 30_000
                }
                plan(trip, places: places)
                return
            }
            let to = (UserDefaults.standard.string(forKey: "demoTo") ?? "Kesselberg,47.6093,11.3407").components(separatedBy: ",")
            guard to.count == 3, let lat = Double(to[1]), let lon = Double(to[2]) else { return }
            plan(to: SavedPlace(name: to[0], detail: "", latitude: lat, longitude: lon, country: "DE"))
            while phase != .preview { try? await Task.sleep(for: .seconds(0.5)) }
            if what == "go" || what == "limit" {
                await rideDemo(toLimit: what == "limit")
                return
            }
            guard what != "place", let line = guide?.path else { return }
            stop()
            routes.filter { $0.name == to[0] }.forEach(delete)
            add(name: to[0], line: line)
            while following?.line.open.isEmpty == false { try? await Task.sleep(for: .seconds(0.5)) }
            if what == "ride" { start() }
        }
    }

    /// Rides up to the first left or right turn, and waits 250 m before it; or up to where a lower speed limit begins.
    @MainActor private func rideDemo(toLimit: Bool) async {
        for _ in 0..<20 where toLimit && report == nil { try? await Task.sleep(for: .seconds(0.5)) }
        guard let guide else { return }
        let turns = guide.maneuvers, limits = report?.limits ?? []
        let lower = limits.indices.dropFirst().first { i in limits[i].from > 900 && limits[i - 1].kmh >= 70 && limits[i].kmh > 0 && limits[i].kmh < limits[i - 1].kmh }
        guard let target = toLimit ? lower.map({ limits[$0].from }) : turns.first(where: { $0.at > 900 && (1...4).contains($0.turn) })?.at ?? turns.last?.at else { return }
        let speed = toLimit ? 22.0 : 14.0
        manager.delegate = nil // the simulator stands still
        start()
        var at = max(0, target - 550)
        while phase == .navigating {
            var before = 0.0, i = 1
            while i < guide.path.count - 1, before + Geo.distance(guide.path[i - 1], guide.path[i]) < at {
                before += Geo.distance(guide.path[i - 1], guide.path[i])
                i += 1
            }
            let a = guide.path[i - 1], b = guide.path[i], share = min(1, (at - before) / max(0.1, Geo.distance(a, b)))
            let here = CLLocationCoordinate2D(latitude: a.latitude + (b.latitude - a.latitude) * share,
                                              longitude: a.longitude + (b.longitude - a.longitude) * share)
            locationManager(manager, didUpdateLocations: [CLLocation(coordinate: here, altitude: 600, horizontalAccuracy: 4, verticalAccuracy: 4,
                                                                     course: Geo.bearing(a, b), speed: speed, timestamp: Date())])
            at = min(target - 250, at + speed)
            try? await Task.sleep(for: .seconds(1))
        }
    }

    // MARK: riding it

    /// Shows the route; `start()` rides it.
    func open(_ route: SavedRoute) {
        guard phase != .navigating, let end = route.line.path.last else { return }
        stop()
        following = route
        joinNearest = false
        leftHandTraffic = NavEngine.drivesLeft(nil)
        destination = SavedPlace(name: route.name, detail: "", latitude: end.latitude, longitude: end.longitude)
        self.route = ShownRoute(route.line.path, distance: route.line.length, time: route.line.travelTime)
        phase = .preview
        startLocating()
        lookAhead(route.line.path, turns: route.line.maneuvers)
        check()
    }

    /// The turns are all known: into the preview, or into the ride going on.
    private func turnsKnown() {
        guard let line = following?.line else { return }
        if phase == .preview {
            route = route?.taking(line.travelTime)
            lookAhead(line.path, turns: line.maneuvers)
        }
        guard phase == .navigating, let p = progress else { return }
        if p.alongM > approachM {
            ride(line, from: riddenOnLine, approach: [])
        } else {
            ride(line, from: joinedAt, approach: approach)
        }
    }

    /// How far along the line the rider is.
    var riddenOnLine: Double {
        max(joinedAt, joinedAt + (progress?.alongM ?? 0) - approachM)
    }

    /// Leads to the line and along it: at the start of the ride, and after leaving it (`back`).
    func joinLine(back: Bool) {
        guard let line = following?.line else { return }
        guard let here = location.map({ NavEngine.core($0.coordinate) }) else {
            fail(String(localized: "Waiting for your position"))
            startLocating()
            return
        }
        var join = line.joining(from: here, after: back ? riddenOnLine : 0, back: back)
        if !back && !joinNearest { join = (0, Geo.distance(here, line.point(at: 0))) }
        if join.off <= 60 {
            ride(line, from: join.at, approach: [])
            return
        }
        asking?.cancel()
        error = nil
        let course = location.flatMap { $0.speed > 3 && $0.course >= 0 ? $0.course : nil }
        asking = Task { @MainActor [weak self] in
            let answer = await self?.ask(here, line.point(at: join.at), asLine: false, course: course)
            guard let self, !Task.isCancelled, let line = self.following?.line else { return }
            self.asking = nil
            guard case .ways(let ways)? = answer else {
                self.fail(String(localized: "No route found"))
                // under way (no network): the line stays on the map, and the way to it is asked for again
                if back && self.phase == .navigating { self.ride(line, from: join.at, approach: []) }
                return
            }
            self.ride(line, from: join.at, approach: ways[0].steps)
        }
    }

    private func ride(_ line: LineRoute, from at: Double, approach: [RouteStep]) {
        let g = line.guide(from: at, approach: approach, leftHandTraffic: leftHandTraffic,
                           arrival: String(localized: "End of the route"))
        joinedAt = at
        self.approach = approach
        approachM = g.length - (line.length - at)
        let speed = line.length / max(1, line.travelTime)
        follow(g, shown: ShownRoute(g.path, distance: g.length, time: g.length / max(5, speed)))
    }
}
