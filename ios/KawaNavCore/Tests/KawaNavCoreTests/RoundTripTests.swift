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

    func testNoNetworkIsAnError() async {
        struct Offline: Error {}
        do {
            _ = try await RoundTrip.plan(.init(start: start, lengthM: 100_000)) { _, _ in throw Offline() }
            XCTFail("no error")
        } catch { XCTAssertTrue(error is Offline) }
    }
}
