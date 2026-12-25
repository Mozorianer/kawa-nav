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
                guard case .way(let route)? = await self?.ask(a, b), !Task.isCancelled else {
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
        case way(MKRoute), none, offline
    }

    private func ask(_ a: Coordinate, _ b: Coordinate) async -> Answer {
        for _ in 0..<6 {
            do {
                let response = try await MKDirections(request: request(from: a, to: b, asLine: true)).calculate()
                return response.routes.first.map(Answer.way) ?? .none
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
                case .way(let way): now.line.apply(NavEngine.steps(way), seconds: way.expectedTravelTime, leftHandTraffic: self.leftHandTraffic)
                case .none: now.line.giveUp()
                case .offline: return
                }
                self.following = now
                if now.line.open.isEmpty {
                    self.store(now)
                    self.turnsKnown()
                } else {
                    try? await Task.sleep(for: .seconds(1.2))
                }
            }
        }
    }

    // MARK: demo

    /// With `-demoNav place`, `gpx` or `ride`: a route in the Alps from the simulator's position, taken as
    /// Apple gives it, turned into an imported one, or that one ridden. `-demoTo "name,lat,lon"` sets where it
    /// goes. For screenshots.
    func demo() {
        guard BikeSession.demo, let what = UserDefaults.standard.string(forKey: "demoNav") else { return }
        consent = true
        startLocating()
        Task { @MainActor in
            while location == nil { try? await Task.sleep(for: .seconds(0.5)) }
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
    func open(_ route: SavedRoute) {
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
        var join = line.joining(from: here, after: back ? riddenOnLine : 0)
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
