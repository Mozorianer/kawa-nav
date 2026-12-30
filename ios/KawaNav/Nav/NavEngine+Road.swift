import CoreLocation
import Foundation
import KawaNavCore
import MapKit

/// The road itself: ways worked out on the phone where there is an offline map, what waits on the way
/// (bends, hazards, petrol), the speed and its limit, and riding without a destination.
extension NavEngine {

    // MARK: ways

    /// A way between two places, from the phone's own roads or from Apple.
    struct Found {
        let steps: [RouteStep]
        let seconds: Double
        let offline: Bool

        var path: [Coordinate] {
            var out: [Coordinate] = []
            for s in steps { for c in s.path where out.last != c { out.append(c) } }
            return out
        }
        var way: RoundTrip.Way { .init(steps: steps, seconds: seconds) }
    }

    enum Answer {
        case ways([Found]), none, offline
    }

    /// The offline roads, when they reach all these places.
    func offline(_ places: Coordinate...) -> OfflineDirections? {
        offline(all: places)
    }

    func offline(all places: [Coordinate]) -> OfflineDirections? {
        guard let graph = maps.graph else { return nil }
        let d = OfflineDirections(graph, sentence: Sentences.maneuver, spoken: { Sentences.spoken($0) })
        return places.allSatisfy { d.covers($0) } ? d : nil
    }

    /// Runs the router beside the main thread; cancelled with the task it is asked from.
    static func beside<T>(_ work: @escaping () throws -> T) async throws -> T {
        let task = Task.detached(priority: .userInitiated) { try work() }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    /// `asLine`: a piece of an imported route, whose roads are the rider's choice already.
    @MainActor
    func ask(_ a: Coordinate, _ b: Coordinate, asLine: Bool, course: Double? = nil) async -> Answer {
        if let d = offline(a, b) {
            var r = Router.Request(points: [a, b], profile: asLine ? RouteProfile(.fastest, avoidUnpaved: false)
                                       : RouteProfile(style, avoidMotorways: avoidHighways, avoidTolls: avoidTolls, avoidUnpaved: avoidGravel,
                                                      avoidRough: avoidRough, avoidObstacles: avoidObstacles))
            r.startCourse = course
            r.leftHandTraffic = leftHandTraffic
            r.reach = 400
            let request = r
            if let answer = try? await NavEngine.beside({ try d.route(request) }) {
                return .ways([Found(steps: answer.steps, seconds: answer.seconds, offline: true)])
            }
            if Task.isCancelled { return .offline }
            // no way on these roads (a ferry, the edge of the map): Apple may know one
        }
        return await ask(request(from: a, to: b, asLine: asLine))
    }

    @MainActor
    func ask(_ request: MKDirections.Request) async -> Answer {
        guard consent else { return .offline }
        for _ in 0..<6 {
            do {
                let response = try await MKDirections(request: request).calculate()
                return response.routes.isEmpty ? .none
                    : .ways(response.routes.map { Found(steps: NavEngine.steps($0), seconds: $0.expectedTravelTime, offline: false) })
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

    /// Why there is no way, when neither the phone nor Apple knew one.
    var noWay: String {
        consent ? String(localized: "No connection to Apple Maps, and no offline map that covers the whole way. With offline maps of the regions it works without a network.")
            : String(localized: "There is no offline map that covers the whole way. Load the regions, or allow Apple Maps in the settings.")
    }

    // MARK: what waits on the way

    /// Looks the shown way over: bends from the line, all else from the offline map.
    func lookAhead(_ path: [Coordinate], turns: [Maneuver]) {
        looking?.cancel()
        let graph = maps.graph, at = turns.map(\.at)
        looking = Task { @MainActor [weak self] in
            guard let r = try? await NavEngine.beside({ RoadReport(path, turns: at, graph: graph) }), let self, !Task.isCancelled else { return }
            self.alerts.move(from: self.report, to: r)
            self.report = r
        }
    }

    func forgetRoad() {
        looking?.cancel()
        report = nil
        notice = nil
        spoken = nil
        limit = nil
        limitAhead = nil
        speedKmh = nil
        alerts = RoadAlerts()
        freePath = nil
    }

    /// Each fix while riding: speed, limit, and what comes next, seen and heard. True when it spoke.
    @discardableResult
    func watchRoad(_ fix: CLLocation, at along: Double, turnAt: Double) -> Bool {
        let speed = max(0, fix.speed), here = NavEngine.core(fix.coordinate)
        speedKmh = fix.speed >= 0 ? Int((speed * 3.6).rounded()) : nil
        if speed > 2, fix.course >= 0 {
            limit = maps.graph?.limit(at: here, course: fix.course)
        }
        // (just after a change of the route the report is still the old one's)
        guard let report, report.path == (phase == .free ? freePath : guide)?.path else {
            notice = nil
            limitAhead = nil
            return false
        }
        let ahead = report.limitAhead(at: along, speed: speed, current: limit)
        if ahead != limitAhead { limitAhead = ahead }
        var next = RoadAlerts.show(report, at: along, speed: speed, turnAt: turnAt)
        if let n = next, !wanted(n) { next = nil }
        if next != notice { notice = next }
        guard let n = alerts.say(report, at: along, speed: speed, turnAt: turnAt, bends: warnBends, now: Date.timeIntervalSinceReferenceDate),
              wanted(n) else { return false }
        spoken = n
        say(Sentences.spoken(n))
        return true
    }

    /// Metres along the road the report is about.
    var roadAlong: Double? { phase == .free ? freeAlong : phase == .navigating ? progress?.alongM : nil }

    private func wanted(_ n: RoadAlerts.Notice) -> Bool {
        switch n.what {
        case .bend: return warnBends != .off
        case .spot: return warnHazards
        }
    }

    /// The next bend for the dash, when the rider wants bends there.
    var dashBend: (turn: Int, metres: Double)? {
        guard bendsOnDash, let report, phase == .navigating || phase == .free else { return nil }
        return RoadAlerts.dashBend(report, at: phase == .free ? freeAlong : progress?.alongM ?? 0, sharpOnly: phase == .navigating)
            .flatMap { $0.metres <= 1000 ? $0 : nil }
    }

    // MARK: without a destination

    /// Just riding: speed, limit, bends and hazards of the road ahead.
    func rideFree() {
        guard phase != .navigating else { return }
        stop()
        leftHandTraffic = NavEngine.drivesLeft(nil)
        setOff(.free)
    }

    func followFree(_ fix: CLLocation) {
        let here = NavEngine.core(fix.coordinate)
        var fresh = true
        if var g = freePath {
            let p = g.progress(at: here)
            freePath = g
            freeAlong = p.alongM
            fresh = p.offRouteM > 25 || p.remainingM < 700
        }
        watchRoad(fix, at: freeAlong, turnAt: .infinity)
        // the road ahead anew: when little of it is left, or another one was taken
        guard fresh, fix.speed > 2, fix.course >= 0, !lookingAhead, let graph = maps.graph else { return }
        lookingAhead = true
        let course = fix.course
        looking = Task { @MainActor [weak self] in
            let found = try? await NavEngine.beside { () -> ([Coordinate], RoadReport)? in
                let path = graph.ahead(of: here, course: course, metres: 2000)
                return path.count > 1 ? (path, RoadReport(path, graph: graph)) : nil
            }
            guard let self else { return }
            self.lookingAhead = false
            guard !Task.isCancelled, self.phase == .free else { return }
            guard let (path, r) = found ?? nil else {
                self.report = nil
                self.freePath = nil
                return
            }
            if path != self.report?.path {
                self.alerts.move(from: self.report, to: r)
                self.report = r
                self.freePath = RouteGuide(path: path, maneuvers: [])
                self.freeAlong = self.location.flatMap { self.freePath?.progress(at: NavEngine.core($0.coordinate)).alongM } ?? 0
            }
        }
    }

    // MARK: petrol

    struct Station: Identifiable, Equatable {
        var id: String { "\(place.id)" }
        let place: SavedPlace
        let metres: Double
    }

    /// Places of the kind around the rider, the nearest first: from the offline map, else from Apple.
    @MainActor
    func around(_ kind: MapPlace.Kind = .fuel) async -> [Station] {
        // just opened: the first position takes a moment
        for _ in 0..<20 where location == nil && !Task.isCancelled { try? await Task.sleep(for: .seconds(0.5)) }
        guard let here = location else { return [] }
        let c = NavEngine.core(here.coordinate), sheets = maps.sheets
        if offline(c) != nil {
            var near: [Station] = []
            if !sheets.isEmpty {
                near = ((try? await NavEngine.beside { MapSearch.around(c, [kind], within: 40_000, in: sheets) }) ?? []).map {
                    Station(place: SavedPlace($0.place), metres: $0.metres)
                }
            } else if kind == .fuel, let graph = maps.graph {
                // a map of an earlier version knows the petrol stations only
                near = ((try? await NavEngine.beside { graph.fuel(near: c, within: 30_000) }) ?? []).map { s in
                    let name = s.name.isEmpty ? PlaceKinds.name(.fuel) : s.name
                    return Station(place: SavedPlace(name: name, detail: "", latitude: s.position.latitude, longitude: s.position.longitude), metres: s.metres)
                }
            }
            if !near.isEmpty { return Array(near.prefix(20)) }
        }
        let categories: [MKPointOfInterestCategory]
        switch kind {
        case .fuel: categories = [.gasStation]
        case .food: categories = [.restaurant]
        case .cafe: categories = [.cafe]
        case .stay: categories = [.hotel]
        case .camping: categories = [.campground]
        case .hospital: categories = [.hospital]
        case .pharmacy: categories = [.pharmacy]
        case .toilets: categories = [.restroom]
        default: return [] // Apple has no such kind
        }
        guard consent else { return [] }
        let request = MKLocalPointsOfInterestRequest(center: here.coordinate, radius: 25_000)
        request.pointOfInterestFilter = MKPointOfInterestFilter(including: categories)
        let items = (try? await MKLocalSearch(request: request).start())?.mapItems ?? []
        return items.map { item in
            let place = SavedPlace(item)
            return Station(place: place, metres: Geo.distance(c, NavEngine.core(place.coordinate)))
        }.sorted { $0.metres < $1.metres }.prefix(12).map { $0 }
    }

    /// Where to fill up on the route shown with so many kilometres left in the tank: nil when it reaches the end.
    func fuelAdvice(rangeKm: Int?) -> (stop: RoadReport.Fuel?, missing: Bool)? {
        guard let report, let rangeKm, rangeKm > 0, report.known > 0.5 else { return nil }
        return report.fuelStop(from: progress?.alongM ?? 0, range: Double(rangeKm) * 1000, length: report.length)
    }

    /// Rides to a place on the way and goes on with the route after it.
    func detour(to place: SavedPlace) {
        switch phase {
        case .navigating:
            let on = resume ?? Resume(following: following, ridden: following == nil ? 0 : riddenOnLine, destination: destination)
            resume = on
            following = nil
            calculate(to: place)
        case .free:
            let was = Resume(following: nil, ridden: 0, destination: nil)
            calculate(to: place, riding: true)
            resume = was
        default:
            plan(to: place)
        }
    }

    /// At the stop: the route goes on from here. False when there is none.
    func goOn() -> Bool {
        guard let on = resume else { return false }
        resume = nil
        if let line = on.following {
            following = line
            destination = on.destination
            joinedAt = on.ridden
            approachM = 0
            progress = nil
            joinLine(back: true)
        } else if let place = on.destination {
            calculate(to: place)
        } else {
            stop()
            rideFree()
        }
        return true
    }
}

/// What a stop on the way interrupts.
struct Resume {
    let following: SavedRoute?
    /// Metres of its line.
    let ridden: Double
    let destination: SavedPlace?
}
