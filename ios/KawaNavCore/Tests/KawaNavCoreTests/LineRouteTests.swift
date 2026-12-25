import XCTest
@testable import KawaNavCore

final class LineRouteTests: XCTestCase {
    /// Metres east and north of a corner in Bavaria.
    private func at(_ x: Double, _ y: Double) -> Coordinate {
        Coordinate(latitude: 48 + y / 111_195, longitude: 11 + x / (111_195 * cos(48 * Double.pi / 180)))
    }

    private func gpx(_ body: String) -> Data {
        Data("<?xml version=\"1.0\"?><gpx version=\"1.1\" xmlns=\"http://www.topografix.com/GPX/1/1\">\(body)</gpx>".utf8)
    }

    func testTrackIsPreferredToRoutePoints() {
        let f = GpxFile(gpx("""
        <metadata><name>File</name></metadata><wpt lat="1" lon="1"><name>Cafe</name></wpt>
        <rte><name>R</name><rtept lat="48" lon="11"/><rtept lat="48.2" lon="11"/></rte>
        <trk><name>Kesselberg &amp; Sylvenstein</name><trkseg><trkpt lat="48" lon="11"><ele>600</ele></trkpt>
        <trkpt lat="48" lon="11"/><trkpt lat="48.1" lon="11.1"/></trkseg><trkseg><trkpt lat="48.2" lon="11.1"/></trkseg></trk>
        """), fallbackName: "x")
        XCTAssertEqual(f?.name, "Kesselberg & Sylvenstein")
        guard case .line(let l)? = f?.content else { return XCTFail("no line") }
        XCTAssertEqual(l.count, 3)
    }

    func testPlacesAndRubbish() {
        let f = GpxFile(gpx("<rte><rtept lat=\"48\" lon=\"11\"><name>A</name></rtept><rtept lat=\"48.2\" lon=\"11\"/></rte>"), fallbackName: "Tour")
        XCTAssertEqual(f?.name, "Tour")
        guard case .places(let p)? = f?.content else { return XCTFail("no places") }
        XCTAssertEqual(p.count, 2)
        XCTAssertNil(GpxFile(Data("hello".utf8), fallbackName: "x"))
        XCTAssertNil(GpxFile(gpx("<wpt lat=\"1\" lon=\"1\"/>"), fallbackName: "x"))
        XCTAssertNil(GpxFile(Data("<html><trkpt lat=\"1\" lon=\"1\"/><trkpt lat=\"2\" lon=\"1\"/></html>".utf8), fallbackName: "x"))
    }

    func testBendsWithoutAService() {
        // north, a junction to the right, then a wide bend back north (radius 100 m)
        var line = [at(0, 0), at(0, 1000), at(1000, 1000)]
        for d in stride(from: 10.0, through: 90, by: 10) {
            let a = d * .pi / 180
            line.append(at(1000 + 100 * sin(a), 1100 - 100 * cos(a)))
        }
        line.append(at(1100, 2000))
        let r = LineRoute(line: line)
        XCTAssertEqual(r.maneuvers.map(\.turn), [2])
        XCTAssertEqual(r.maneuvers[0].at, 1000, accuracy: 5)
        XCTAssertEqual(r.guide().maneuvers.last?.turn, KawaProtocol.turnDestination)
    }

    func testTheServicesSentencesOnTheSameRoad() {
        var r = LineRoute(line: [at(0, 0), at(0, 1000), at(1000, 1000)])
        XCTAssertEqual(r.open.count, 1)
        let same = r.apply([RouteStep(path: [at(5, 0)], instruction: ""),
                            RouteStep(path: [at(5, 0), at(5, 990)], instruction: "Rechts abbiegen auf B 11"),
                            RouteStep(path: [at(5, 990), at(1000, 990)], instruction: "Ankunft")], seconds: 120)
        XCTAssertTrue(same)
        XCTAssertTrue(r.open.isEmpty)
        XCTAssertEqual(r.maneuvers.count, 1)
        XCTAssertEqual(r.maneuvers[0].turn, 2)
        XCTAssertEqual(r.maneuvers[0].instruction, "Rechts abbiegen auf B 11")
        XCTAssertEqual(r.travelTime, 120, accuracy: 2)
    }

    func testAnotherWayIsAskedInHalvesAndThenLeft() {
        var r = LineRoute(line: [at(0, 0), at(0, 1500), at(1500, 1500)])
        let shortcut = [RouteStep(path: [at(0, 0), at(1500, 1500)], instruction: "Weiter auf A 95")]
        XCTAssertFalse(r.apply(shortcut, seconds: 60))
        XCTAssertEqual(r.open.count, 2)
        XCTAssertEqual(r.open[0].to, 1500, accuracy: 1)
        var asked = 0
        while !r.open.isEmpty && asked < 50 {
            r.giveUp()
            asked += 1
        }
        XCTAssertLessThan(asked, 10)
        // the junction keeps its arrow, without a sentence
        XCTAssertEqual(r.maneuvers.map(\.turn), [2])
        XCTAssertEqual(r.maneuvers[0].instruction, "")
    }

    func testAJunctionWhereTwoPiecesMeetCountsOnce() {
        // 10 km: two pieces that meet at the corner after 5 km
        var r = LineRoute(line: [at(0, 0), at(0, 5000), at(5000, 5000)])
        XCTAssertEqual(r.open.count, 2)
        r.apply([RouteStep(path: [at(0, 0), at(0, 5000)], instruction: "Turn right"),
                 RouteStep(path: [at(0, 5000), at(200, 5000)], instruction: "Arrive")], seconds: 300)
        r.apply([RouteStep(path: [at(0, 4999), at(0, 5000)], instruction: "Turn right"),
                 RouteStep(path: [at(0, 5000), at(5000, 5000)], instruction: "Arrive")], seconds: 300)
        XCTAssertEqual(r.maneuvers.count, 1)
        XCTAssertEqual(r.maneuvers[0].turn, 2)
    }

    func testJoiningOnTheWayAndRidingOn() {
        let r = LineRoute(line: [at(0, 0), at(0, 3000), at(3000, 3000)])
        XCTAssertEqual(r.joining(from: at(10, 500)).at, 500, accuracy: 2)
        // 300 m off: led to a point a little further on, never back before what is ridden
        XCTAssertEqual(r.joining(from: at(-300, 500)).at, 700, accuracy: 3)
        XCTAssertEqual(r.joining(from: at(-300, 500), after: 2000).at, 2200, accuracy: 3)
        var g = r.guide(from: 700, approach: [RouteStep(path: [at(-300, 500), at(-300, 700)], instruction: "Turn right"),
                                              RouteStep(path: [at(-300, 700), at(0, 700)], instruction: "Arrive")])
        XCTAssertEqual(g.maneuvers.map(\.turn), [2, 2, KawaProtocol.turnDestination])
        XCTAssertEqual(g.length, 500 + 2300 + 3000, accuracy: 5)
        XCTAssertEqual(g.progress(at: at(0, 1500)).distanceToNextM, 1500, accuracy: 5)
    }

    func testRoundTripDoesNotArriveAtItsStart() {
        var g = LineRoute(line: [at(0, 0), at(0, 2000), at(2000, 2000), at(2000, 0), at(1, 1)]).guide()
        XCTAssertFalse(g.progress(at: at(0, 0)).arrived)
        XCTAssertFalse(g.progress(at: at(0, 100)).arrived)
        XCTAssertEqual(g.progress(at: at(0, 1000)).next?.turn, 2)
    }

    func testATurnIntoAStreetBesideTheServicesWayKeepsItsArrow() {
        // the line goes round a block 35 m deep, the service straight past it
        var r = LineRoute(line: [at(0, 0), at(0, 1000), at(-35, 1000), at(-35, 1200), at(0, 1200), at(0, 2000)])
        XCTAssertEqual(r.maneuvers.map(\.turn), [1, 2, 2, 1].prefix(r.maneuvers.count).map { $0 })
        XCTAssertTrue(r.apply([RouteStep(path: [at(0, 0), at(0, 2000)], instruction: "Arrive")], seconds: 120))
        XCTAssertFalse(r.maneuvers.isEmpty)
    }

    func testABendTheServiceTakesWithoutAWordIsNoTurn() {
        let line = [at(0, 0), at(0, 1000), at(1000, 1000)]
        var r = LineRoute(line: line)
        XCTAssertEqual(r.maneuvers.count, 1)
        XCTAssertTrue(r.apply([RouteStep(path: line, instruction: "Arrive")], seconds: 120))
        XCTAssertTrue(r.maneuvers.isEmpty)
    }

    func testTheProgressNeverGoesBack() {
        var r = LineRoute(line: [at(0, 0), at(0, 20_000)]), last = 0.0, asked = 0
        while !r.open.isEmpty && asked < 200 {
            // every third piece fits, the others are asked again in halves
            if asked % 3 == 0 {
                let (a, b) = r.ends(of: r.open[0])
                XCTAssertTrue(r.apply([RouteStep(path: [a, b], instruction: "")], seconds: 100))
            } else {
                r.giveUp()
            }
            XCTAssertGreaterThanOrEqual(r.checked, last)
            last = r.checked
            asked += 1
        }
        XCTAssertEqual(last, 1)
    }

    func testLeavingARoundTripNearItsStartLeadsBackToItsBeginning() {
        // the way home runs 150 m beside the way out
        let r = LineRoute(line: [at(0, 0), at(0, 10_000), at(150, 10_000), at(150, 0)])
        XCTAssertEqual(r.joining(from: at(140, 500), after: 300, back: true).at, 700, accuracy: 20)
        XCTAssertEqual(r.joining(from: at(20, 20)).at, 20, accuracy: 2)
        var g = r.guide()
        _ = g.progress(at: at(0, 200))
        XCTAssertLessThan(g.progress(at: at(140, 300)).alongM, 1000)
        // no position for a long while: found again far ahead
        XCTAssertEqual(g.progress(at: at(0, 9000)).alongM, 9000, accuracy: 5)
    }

    func testLeadingTheLineThroughAnotherPoint() {
        var r = LineRoute(line: [at(0, 0), at(0, 10_000), at(3000, 10_000)])
        while !r.open.isEmpty { r.giveUp() }
        let via = at(500, 5000), piece = r.detour(through: via)
        XCTAssertEqual(piece.from, 4000, accuracy: 20)
        XCTAssertEqual(piece.to, 6000, accuracy: 20)
        let there = RoundTrip.Way(steps: [RouteStep(path: [at(0, 4000), at(500, 4000)], instruction: "Turn left"),
                                          RouteStep(path: [at(500, 4000), via], instruction: "Arrive")], seconds: 100)
        let on = RoundTrip.Way(steps: [RouteStep(path: [via, at(500, 6000)], instruction: "Turn left"),
                                       RouteStep(path: [at(500, 6000), at(0, 6000)], instruction: "Arrive")], seconds: 100)
        let n = r.replacing(from: piece.from, to: piece.to, with: [there, on])
        XCTAssertEqual(n.length, r.length + 1000, accuracy: 50)
        XCTAssertLessThan(Ruler(n.path).nearest(via, from: 0).off, 5)
        // the turn behind the change is kept, at its new place
        XCTAssertEqual(n.maneuvers.last?.turn, 2)
        XCTAssertEqual(n.maneuvers.last?.at ?? 0, 11_000, accuracy: 50)
        XCTAssertEqual(n.reversed.path.first, r.path.last)
    }

    func testARouteWrittenAndReadAgain() {
        let line = [at(0, 0), at(0, 1000), at(1000, 1000)]
        let f = GpxFile(Data(RideGpx.write(line: line, name: "A & B").utf8), fallbackName: "x")
        XCTAssertEqual(f?.name, "A & B")
        guard case .line(let l)? = f?.content else { return XCTFail("no line") }
        XCTAssertEqual(l.count, 3)
    }

    func testSavedAndReadBack() throws {
        let r = LineRoute(line: [at(0, 0), at(0, 1000), at(1000, 1000)])
        let back = try JSONDecoder().decode(LineRoute.self, from: JSONEncoder().encode(r))
        XCTAssertEqual(back.maneuvers, r.maneuvers)
        XCTAssertEqual(back.open, r.open)
    }
}
