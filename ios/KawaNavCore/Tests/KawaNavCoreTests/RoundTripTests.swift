import XCTest
@testable import KawaNavCore

final class RoundTripTests: XCTestCase {
    private let start = Coordinate(latitude: 52.75, longitude: 13.1)

    private func at(_ x: Double, _ y: Double) -> Coordinate {
        Coordinate(latitude: start.latitude + y / 111_195,
                   longitude: start.longitude + x / (111_195 * cos(start.latitude * Double.pi / 180)))
    }

    /// East first, then north, as on a chequered road net; one turn between.
    private func corner(_ a: Coordinate, _ b: Coordinate) -> [RouteStep] {
        let m = Coordinate(latitude: a.latitude, longitude: b.longitude)
        return [RouteStep(path: [a], instruction: ""), RouteStep(path: [a, m], instruction: "Turn left"),
                RouteStep(path: [m, b], instruction: "Arrive")]
    }

    private func wiggly(_ a: Coordinate, _ b: Coordinate) -> [RouteStep] {
        let n = 200
        let path = (0...n).map { i -> Coordinate in
            let f = Double(i) / Double(n), side = i == 0 || i == n ? 0 : 0.0006 * sin(Double(i))
            return Coordinate(latitude: a.latitude + (b.latitude - a.latitude) * f + side,
                              longitude: a.longitude + (b.longitude - a.longitude) * f)
        }
        return [RouteStep(path: path, instruction: "Arrive")]
    }

    func testLengthComesOutNearTheWish() async throws {
        for km in [30.0, 80, 150, 300] {
            for shape in RoundTrip.Shape.allCases {
                var r = RoundTrip.Request(start: start, lengthM: km * 1000), asked = 0
                r.shape = shape
                let trip = try await RoundTrip.plan(r) { a, b in
                    asked += 1
                    return [.init(steps: self.corner(a, b), seconds: Geo.distance(a, b) / 15)]
                }
                let line = try XCTUnwrap(trip)
                XCTAssertEqual(line.length / 1000, km, accuracy: km * 0.13, "\(shape)")
                XCTAssertLessThanOrEqual(asked, RoundTrip.questions)
                XCTAssertLessThan(Geo.distance(line.path[0], start), 1)
                XCTAssertLessThan(Geo.distance(line.path[line.path.count - 1], start), 1)
                XCTAssertGreaterThan(line.travelTime, 60)
            }
        }
    }

    func testItHeadsWhereItIsAskedTo() async throws {
        var r = RoundTrip.Request(start: start, lengthM: 100_000)
        r.heading = 90
        let trip = try await RoundTrip.plan(r) { a, b in [.init(steps: self.corner(a, b), seconds: 600)] }
        let line = try XCTUnwrap(trip)
        let far = try XCTUnwrap(line.path.max { Geo.distance($0, self.start) < Geo.distance($1, self.start) })
        XCTAssertLessThan(abs(Geo.angleDiff(90, Geo.bearing(start, far))), 60)
    }

    func testSameSeedSameTripAnotherSeedAnotherOne() async throws {
        var r = RoundTrip.Request(start: start, lengthM: 100_000)
        let ask: (Coordinate, Coordinate) async throws -> [RoundTrip.Way] = { [.init(steps: self.corner($0, $1), seconds: 600)] }
        let one = try await RoundTrip.plan(r, ask: ask), same = try await RoundTrip.plan(r, ask: ask)
        XCTAssertEqual(one, same)
        r.seed = 1
        let other = try await RoundTrip.plan(r, ask: ask)
        XCTAssertNotEqual(one, other)
    }

    func testWindingTakesTheBendsAndQuickTheTime() {
        let a = at(0, 0), b = at(10_000, 0)
        let straight = RoundTrip.Way(steps: [RouteStep(path: [a, b], instruction: "Arrive")], seconds: 400)
        let winding = RoundTrip.Way(steps: wiggly(a, b), seconds: 700)
        XCTAssertGreaterThan(RoundTrip.curviness(winding.guide.path), 300)
        XCTAssertLessThan(RoundTrip.curviness(straight.guide.path), 5)
        let none = RoundTrip.Ridden(near: start)
        XCTAssertEqual(RoundTrip.choose([straight, winding], .winding, none)?.seconds, 700)
        XCTAssertEqual(RoundTrip.choose([straight, winding], .quick, none)?.seconds, 400)
        XCTAssertNil(RoundTrip.choose([], .quick, none))
    }

    func testATrackIsNoWindingRoad() {
        let a = at(0, 0), b = at(10_000, 0)
        let road = RoundTrip.Way(steps: [RouteStep(path: [a, at(5000, 2000), b], instruction: "Arrive")], seconds: 600)
        let track = RoundTrip.Way(steps: wiggly(a, b), seconds: 2400)
        XCTAssertEqual(RoundTrip.choose([road, track], .winding, RoundTrip.Ridden(near: start))?.seconds, 600)
    }

    func testARoadAlreadyRiddenIsAvoided() {
        let a = at(3000, 0), b = at(13_000, 0)
        let old = RoundTrip.Way(steps: [RouteStep(path: [a, b], instruction: "Arrive")], seconds: 400)
        let other = RoundTrip.Way(steps: [RouteStep(path: [a, at(8000, 3000), b], instruction: "Arrive")], seconds: 600)
        var ridden = RoundTrip.Ridden(near: start)
        ridden.add([b, a])
        XCTAssertEqual(RoundTrip.choose([old, other], .quick, ridden)?.seconds, 600)
    }

    func testAStubToACornerIsCutAway() {
        // east to a junction, 800 m up a dead end to the corner, back down, on to the east
        var a = RoundTrip.Leg(.init(steps: [RouteStep(path: [at(0, 0), at(5000, 0)], instruction: "Turn left"),
                                            RouteStep(path: [at(5000, 0), at(5000, 800)], instruction: "Arrive")], seconds: 400))
        var b = RoundTrip.Leg(.init(steps: [RouteStep(path: [at(5000, 800), at(5000, 0)], instruction: "Turn left"),
                                            RouteStep(path: [at(5000, 0), at(9000, 0)], instruction: "Turn right"),
                                            RouteStep(path: [at(9000, 0), at(9000, -3000)], instruction: "Arrive")], seconds: 500))
        RoundTrip.cutStub(&a, &b)
        XCTAssertEqual(a.length, 5000, accuracy: 30)
        XCTAssertEqual(b.length, 7000, accuracy: 30)
        let line = LineRoute(legs: [a, b])
        XCTAssertEqual(line.maneuvers.map(\.instruction), ["Turn right"])
        XCTAssertEqual(line.maneuvers[0].at, 9000, accuracy: 40)
        XCTAssertEqual(line.open.count, 1)
        XCTAssertEqual(line.checked, 0)
    }

    func testCornersWithoutRoadsAreLeftOutAndNoRoadsAtAllGiveNothing() async throws {
        let r = RoundTrip.Request(start: start, lengthM: 100_000)
        var n = 0
        let some = try await RoundTrip.plan(r) { a, b in
            n += 1
            return n == 2 ? [] : [.init(steps: self.corner(a, b), seconds: 600)]
        }
        XCTAssertNotNil(some)
        let nothing = try await RoundTrip.plan(r) { _, _ in [] }
        XCTAssertNil(nothing)
    }

    // MARK: places to pass, another end

    private func passes(_ line: LineRoute, _ p: Coordinate, within metres: Double = 60) -> Bool {
        Ruler(line.path).nearest(p, from: 0).off <= metres
    }

    func testARoundTripPassesEveryPlace() async throws {
        let sets = [[at(12_000, 5000)], [at(20_000, 0), at(-5000, 14_000)], [at(500, 300)],
                    [at(9000, 9000), at(-9000, 9000), at(9000, -9000), at(-9000, -9000), at(0, 15_000)]]
        for places in sets {
            for seed in 0..<4 {
                var r = RoundTrip.Request(start: start, lengthM: 140_000), asked = 0
                r.vias = places
                r.seed = UInt64(seed)
                let trip = try await RoundTrip.plan(r) { a, b in
                    asked += 1
                    return [.init(steps: self.corner(a, b), seconds: Geo.distance(a, b) / 15)]
                }
                let line = try XCTUnwrap(trip)
                for p in places { XCTAssertTrue(passes(line, p), "\(places.count) places, seed \(seed)") }
                XCTAssertEqual(line.length, 140_000, accuracy: 140_000 * 0.15, "\(places.count) places, seed \(seed)")
                XCTAssertLessThan(Geo.distance(line.path[0], line.path[line.path.count - 1]), 1)
                XCTAssertLessThanOrEqual(asked, RoundTrip.questions)
            }
        }
    }

    func testPlacesCountMoreThanTheLength() async throws {
        var r = RoundTrip.Request(start: start, lengthM: 30_000)
        r.vias = [at(40_000, 10_000)]
        let trip = try await RoundTrip.plan(r) { a, b in [.init(steps: self.corner(a, b), seconds: 600)] }
        let line = try XCTUnwrap(trip)
        XCTAssertTrue(passes(line, r.vias[0]))
        XCTAssertLessThan(line.length, 105_000)
        // and no trip without one of them
        let place = r.vias[0]
        let none = try await RoundTrip.plan(r) { a, b in b == place ? [] : [.init(steps: self.corner(a, b), seconds: 600)] }
        XCTAssertNil(none)
    }

    func testFromHereToThereWithADetour() async throws {
        let end = at(40_000, 20_000)
        for extra in [nil, 10_000.0, 30_000, 80_000] as [Double?] {
            var r = RoundTrip.Request(start: start, lengthM: 0)
            r.end = end
            r.extraM = extra
            r.vias = [at(15_000, 15_000)]
            let trip = try await RoundTrip.plan(r) { a, b in [.init(steps: self.corner(a, b), seconds: 600)] }
            let line = try XCTUnwrap(trip)
            XCTAssertEqual(line.length, 60_000 + (extra ?? 0), accuracy: max(5000, (extra ?? 0) * 0.25), "\(extra ?? -1)")
            XCTAssertLessThan(Geo.distance(line.path[0], start), 1)
            XCTAssertLessThan(Geo.distance(line.path[line.path.count - 1], end), 1)
            XCTAssertTrue(passes(line, r.vias[0]))
        }
    }

    func testTheShortestOrderOrTheOneGiven() {
        var r = RoundTrip.Request(start: start, lengthM: 100_000)
        r.end = at(50_000, 0)
        r.vias = [at(40_000, 0), at(10_000, 0), at(30_000, 0), at(20_000, 0)]
        XCTAssertEqual(r.anchors, [at(0, 0), at(10_000, 0), at(20_000, 0), at(30_000, 0), at(40_000, 0), at(50_000, 0)])
        r.keepOrder = true
        XCTAssertEqual(r.anchors, [start] + r.vias + [at(50_000, 0)])
    }

    func testTheWayToAPlaceInADeadEndStays() {
        // 1 km up to the place and back down; and the same stub at another corner without one
        let line = LineRoute(line: [at(0, 0), at(5000, 0), at(5000, 1000), at(5000, 0), at(12_000, 0), at(12_000, 1000), at(12_000, 0), at(20_000, 0)])
        XCTAssertEqual(line.withoutSpurs(keeping: [at(5000, 1000)]).length, 22_000, accuracy: 60)
        XCTAssertEqual(line.withoutSpurs(keeping: []).length, 20_000, accuracy: 60)
    }

    func testNoNetworkIsAnError() async {
        struct Offline: Error {}
        do {
            _ = try await RoundTrip.plan(.init(start: start, lengthM: 100_000)) { _, _ in throw Offline() }
            XCTFail("no error")
        } catch { XCTAssertTrue(error is Offline) }
    }

    // MARK: spurs, surface, changing

    /// Asked for and answered: straight there.
    private func straight(_ stops: [Coordinate]) -> [RoundTrip.Way] {
        zip(stops, stops.dropFirst()).map { a, b in .init(steps: [RouteStep(path: [a, b], instruction: "Arrive")], seconds: 100) }
    }

    /// 20 km round, with a way out and back of 1 km at the far corner that ends in a small loop.
    private var outlier: LineRoute {
        var l = LineRoute(line: [at(0, 0), at(0, 5000), at(5000, 5000), at(5000, 6000), at(5040, 6060), at(5060, 6000), at(5005, 5950),
                                 at(5005, 5000), at(5000, 0), at(0, 0)])
        while !l.open.isEmpty { l.giveUp() }
        return l
    }

    func testAnOutAndBackIsFoundAndCut() {
        let s = outlier.spurs()
        XCTAssertEqual(s.count, 1)
        XCTAssertEqual(s.first?.from ?? 0, 10_000, accuracy: 60)
        XCTAssertEqual(s.first?.length ?? 0, 2100, accuracy: 150)
        let cut = outlier.withoutSpurs()
        XCTAssertEqual(cut.length, 20_000, accuracy: 80)
        XCTAssertTrue(cut.spurs().isEmpty)
    }

    func testRoundTripsAndHairpinsAreNoSpurs() {
        XCTAssertTrue(LineRoute(line: [at(0, 0), at(0, 3000), at(3000, 3000), at(3000, 0), at(0, 0)]).spurs().isEmpty)
        // a pass road, its arms 40 m apart
        let pass = (0..<12).flatMap { i -> [Coordinate] in
            let y = Double(i) * 40
            return i % 2 == 0 ? [at(0, y), at(300, y)] : [at(300, y), at(0, y)]
        }
        XCTAssertTrue(LineRoute(line: pass).spurs().isEmpty)
        // the same road home at the end of a trip is the trip's own
        XCTAssertTrue(LineRoute(line: [at(0, 0), at(0, 2000), at(4000, 6000), at(-4000, 6000), at(3, 2000), at(3, 0)]).spurs().isEmpty)
    }

    func testPointsAreMovedTakenOutAndAdded() {
        var l = LineRoute(line: [at(0, 0), at(0, 40_000)])
        while !l.open.isEmpty { l.giveUp() }
        let e = RouteEdit(l)
        XCTAssertEqual(e.marks.count, 5)
        let place = at(3000, 20_000)
        let moved = e.moving(2, to: place, straight(e.stops(moving: 2, to: place)))
        XCTAssertEqual(moved.marks.count, 5)
        XCTAssertLessThan(Geo.distance(moved.points[2], place), 20)
        XCTAssertLessThan(Geo.distance(moved.points[4], e.points[4]), 20)
        XCTAssertGreaterThan(moved.line.length, l.length + 1000)
        let out = moved.without(2, straight(moved.stops(without: 2)))
        XCTAssertEqual(out.marks.count, 4)
        XCTAssertEqual(out.line.length, l.length, accuracy: 20)
        let more = e.leading(through: at(500, 3000), straight(e.stops(through: at(500, 3000))))
        XCTAssertEqual(more.marks.count, 6)
        XCTAssertEqual(more.marks, more.marks.sorted())
        XCTAssertLessThan(Geo.distance(more.points[0], at(500, 3000)), 20)
        let back = e.reversed
        XCTAssertLessThan(Geo.distance(back.points[0], e.points[4]), 5)
    }

    func testCuttingASpurKeepsTheOtherPoints() {
        let e = RouteEdit(outlier)
        let cut = e.cutting(outlier.spurs()[0])
        XCTAssertEqual(cut.line.length, 20_000, accuracy: 80)
        XCTAssertLessThan(Geo.distance(cut.points[cut.points.count - 1], e.points[e.points.count - 1]), 30)
    }
}
