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
            guard consent else {
                fail(String(localized: "This file holds places only: agree to Apple Maps first, then open it again."))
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
        if consent && phase != .navigating { open(route) }
    }

    /// Places without the road between them: Apple's way from each to the next.
    private func connect(_ places: [Coordinate], name: String) {
        checking?.cancel()
        checking = Task { @MainActor [weak self] in
            var line: [Coordinate] = []
            for (a, b) in zip(places, places.dropFirst()) {
                guard case .ways(let ways)? = await self?.ask(a, b), let route = ways.first, !Task.isCancelled else {
                    self?.fail(String(localized: "No route found"))
                    return
                }
                line += NavEngine.coordinates(of: route.polyline)
            }
            self?.add(name: name, line: line)
        }
    }

    // MARK: the turns

    private enum Answer {
        case ways([MKRoute]), none, offline
    }

    private func ask(_ a: Coordinate, _ b: Coordinate) async -> Answer {
        await ask(request(from: a, to: b, asLine: true))
    }

    private func ask(_ request: MKDirections.Request) async -> Answer {
        for _ in 0..<6 {
            do {
                let response = try await MKDirections(request: request).calculate()
                return response.routes.isEmpty ? .none : .ways(response.routes)
            } catch let error as MKError where error.code == .loadingThrottled {
                // Apple answers about fifty a minute
                try? await Task.sleep(for: .seconds(15))
                if Task.isCancelled { return .offline }
            } catch let error as MKError where error.code == .directionsNotFound {
                return .none
            } catch {
                return .offline
            }
        }
        return .offline
    }

    /// Looks the open pieces of the route up, one after the other. Without the network it stops; opening
    /// the route again goes on.
    func check() {
        checking?.cancel()
        guard consent, let id = following?.id, following?.line.open.isEmpty == false else { return }
        checking = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, let route = self.following, route.id == id,
                  let leg = route.line.open.first {
                let (a, b) = route.line.ends(of: leg)
                let answer = await self.ask(a, b)
                guard !Task.isCancelled, var now = self.following, now.id == id else { return }
                switch answer {
                case .ways(let ways): now.line.apply(NavEngine.steps(ways[0]), seconds: ways[0].expectedTravelTime, leftHandTraffic: self.leftHandTraffic)
                case .none: now.line.giveUp()
                case .offline: return
                }
                self.following = now
                if now.line.open.isEmpty {
                    if self.isSaved(now) { self.store(now) }
                    self.turnsKnown()
                } else {
                    try? await Task.sleep(for: .seconds(1.2))
                }
            }
        }
    }

    // MARK: round trips

    /// Plans a round trip and shows it. It is kept when it is ridden or saved, not before.
    func plan(_ trip: RoundTrip.Request, name: String?) {
        guard consent, phase != .navigating else { return }
        stop()
        phase = .planning
        planningTrip = true
        startLocating()
        var wish = trip
        wish.leftHandTraffic = NavEngine.drivesLeft(nil)
        let trip = wish
        checking = Task { @MainActor [weak self] in
            var line: LineRoute?, offline = false, unpaved: [Surface.Stretch]?
            do {
                let trips = try await RoundTrip.trips(trip) { a, b in try await self?.ways(a, b, for: trip) ?? [] }
                line = trips.first
                if SurfaceCheck.wanted {
                    // the best trip without gravel, else the one with the least of it
                    for t in trips.prefix(3) {
                        guard let s = await SurfaceCheck.stretches(of: t) else { break }
                        if unpaved == nil || SurfaceCheck.metres(s) < SurfaceCheck.metres(unpaved!) { (line, unpaved) = (t, s) }
                        if SurfaceCheck.metres(s) < 200 { break }
                    }
                }
            } catch { offline = true }
            guard let self, !Task.isCancelled else { return }
            self.planningTrip = false
            self.phase = .idle
            guard let line else {
                self.fail(offline ? String(localized: "Apple Maps cannot be reached. Try again with a better connection.")
                                  : String(localized: "No round trip found here. Try another length or direction."))
                self.restIfIdle()
                return
            }
            let km = Format.distance(line.length)
            let title = name.map { String(localized: "Round trip \(km), \($0)") } ?? String(localized: "Round trip \(km)")
            self.open(SavedRoute(id: UUID().uuidString, name: title, created: Date(), line: line), surface: unpaved)
            self.trip = trip
            self.tripName = name
        }
    }

    /// The same wish, another trip.
    func anotherTrip() {
        guard var next = trip else { return }
        next.seed &+= 1
        plan(next, name: tripName)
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
            return ways.map { .init(steps: NavEngine.steps($0), seconds: $0.expectedTravelTime, leftHandTraffic: trip.leftHandTraffic) }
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
        let (trip, name) = (self.trip, tripName)
        open(route)
        (self.trip, tripName) = (trip, name)
    }

    /// The ways from stop to stop for a changed piece of a route, nil when no road goes there.
    @MainActor
    func ways(along stops: [Coordinate]) async -> [RoundTrip.Way]? {
        var ways: [RoundTrip.Way] = []
        for (a, b) in zip(stops, stops.dropFirst()) {
            guard case .ways(let answer) = await ask(a, b) else { return nil }
            ways.append(.init(steps: NavEngine.steps(answer[0]), seconds: answer[0].expectedTravelTime,
                              leftHandTraffic: leftHandTraffic))
        }
        return ways
    }

    // MARK: demo

    /// With `-demoNav trip`: a round trip. With `place`, `gpx` or `ride`: a route in the Alps from the simulator's position, taken as
    /// Apple gives it, turned into an imported one, or that one ridden. `-demoTo "name,lat,lon"` sets where it
    /// goes. For screenshots.
    func demo() {
        guard BikeSession.demo, let what = UserDefaults.standard.string(forKey: "demoNav") else { return }
        consent = true
        startLocating()
        Task { @MainActor in
            while location == nil { try? await Task.sleep(for: .seconds(0.5)) }
            if what == "trip", let here = location {
                plan(RoundTrip.Request(start: NavEngine.core(here.coordinate), lengthM: 80_000), name: nil)
                return
            }
            let to = (UserDefaults.standard.string(forKey: "demoTo") ?? "Kesselberg,47.6093,11.3407").components(separatedBy: ",")
            guard to.count == 3, let lat = Double(to[1]), let lon = Double(to[2]) else { return }
            plan(to: SavedPlace(name: to[0], detail: "", latitude: lat, longitude: lon, country: "DE"))
            while phase != .preview { try? await Task.sleep(for: .seconds(0.5)) }
            guard what != "place", let line = guide?.path else { return }
            stop()
            routes.filter { $0.name == to[0] }.forEach(delete)
            add(name: to[0], line: line)
            while following?.line.open.isEmpty == false { try? await Task.sleep(for: .seconds(0.5)) }
            if what == "ride" { start() }
        }
    }

    // MARK: riding it

    /// Shows the route; `start()` rides it.
    func open(_ route: SavedRoute, surface known: [Surface.Stretch]? = nil) {
        guard consent, phase != .navigating, let end = route.line.path.last else { return }
        stop()
        following = route
        joinNearest = false
        leftHandTraffic = NavEngine.drivesLeft(nil)
        destination = SavedPlace(name: route.name, detail: "", latitude: end.latitude, longitude: end.longitude)
        self.route = ShownRoute(route.line.path, distance: route.line.length, time: route.line.travelTime)
        phase = .preview
        startLocating()
        check()
        if let known { surface = .known(known) } else { lookAtSurface() }
    }

    /// Asks OpenStreetMap for gravel on the route shown, when the rider wants that.
    private func lookAtSurface() {
        guard SurfaceCheck.wanted, let route = following else { return }
        surface = .checking
        surfacing = Task { @MainActor [weak self] in
            let s = await SurfaceCheck.stretches(of: route.line)
            guard let self, !Task.isCancelled, self.following?.id == route.id else { return }
            self.surface = s.map(SurfaceState.known) ?? .failed
        }
    }

    /// The turns are all known: into the preview, or into the ride going on.
    private func turnsKnown() {
        guard let line = following?.line else { return }
        if phase == .preview { route = route?.taking(line.travelTime) }
        guard phase == .navigating, let p = progress else { return }
        if p.alongM > approachM {
            ride(line, from: riddenOnLine, approach: [])
        } else {
            ride(line, from: joinedAt, approach: approach)
        }
    }

    /// How far along the line the rider is.
    private var riddenOnLine: Double {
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
        directions?.cancel()
        let d = MKDirections(request: request(from: here, to: line.point(at: join.at), asLine: false))
        directions = d
        error = nil
        d.calculate { [weak self] response, failure in
            guard let self, self.directions === d, let line = self.following?.line else { return }
            self.directions = nil
            guard let way = response?.routes.first else {
                self.fail(failure?.localizedDescription ?? String(localized: "No route found"))
                return
            }
            self.ride(line, from: join.at, approach: NavEngine.steps(way))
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
