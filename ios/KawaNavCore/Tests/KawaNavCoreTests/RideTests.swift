import XCTest
@testable import KawaNavCore

final class RideTests: XCTestCase {

    /// Steps once a second and returns the events with their time.
    private func run(_ r: inout AutoRide, _ seconds: ClosedRange<Int>, linked: Bool, kmh: Double?, auto: Bool = true,
                     stop: Int = 15) -> [String] {
        var out: [String] = []
        for t in seconds {
            for e in r.step(now: Double(t), linked: linked, kmh: kmh, auto: auto, stopMinutes: stop) { out.append("\(t) \(e)") }
        }
        return out
    }

    func testStartsWhenRidingNotWhenWarmingUp() {
        var r = AutoRide()
        XCTAssertEqual(run(&r, 0...300, linked: true, kmh: 0), [])
        XCTAssertEqual(run(&r, 301...305, linked: true, kmh: 8), []) // rolled a little
        XCTAssertEqual(run(&r, 306...310, linked: true, kmh: 0), [])
        XCTAssertEqual(run(&r, 311...330, linked: true, kmh: 40), ["321 start"])
        // a long wait at the lights stays in the ride
        XCTAssertEqual(run(&r, 331...2000, linked: true, kmh: 0), [])
    }

    func testOffWhenNotWanted() {
        var r = AutoRide()
        XCTAssertEqual(run(&r, 0...60, linked: true, kmh: 80, auto: false), [])
        XCTAssertEqual(run(&r, 61...120, linked: false, kmh: 80), []) // the phone in a car
    }

    func testFuelStopIsTheSameRide() {
        var r = AutoRide()
        _ = run(&r, 0...100, linked: true, kmh: 60)
        _ = run(&r, 101...105, linked: true, kmh: 0)
        XCTAssertEqual(run(&r, 106...106, linked: false, kmh: 0), ["106 wait"])
        XCTAssertFalse(r.droppedWhileMoving)
        // the app is suspended; the ignition comes on ten minutes later
        XCTAssertEqual(run(&r, 700...701, linked: true, kmh: 0), ["700 resume"])
    }

    func testNextMorningIsANewRide() {
        var r = AutoRide()
        _ = run(&r, 0...100, linked: true, kmh: 60)
        _ = run(&r, 101...101, linked: true, kmh: 0)
        _ = run(&r, 102...102, linked: false, kmh: nil)
        XCTAssertEqual(run(&r, 50_000...50_020, linked: true, kmh: 30), ["50000 finish", "50010 start"])
    }

    func testDropoutWhileRidingWaitsEvenWhenEndingAtOnce() {
        var r = AutoRide()
        _ = run(&r, 0...100, linked: true, kmh: 90)
        XCTAssertEqual(run(&r, 101...350, linked: false, kmh: 90, stop: 0), ["101 wait"])
        XCTAssertTrue(r.droppedWhileMoving)
        XCTAssertEqual(run(&r, 351...351, linked: true, kmh: 90, stop: 0), ["351 resume"])
        XCTAssertEqual(run(&r, 352...700, linked: false, kmh: 90, stop: 0), ["352 wait", "651 finish"])
    }

    func testStoppedByHandStaysStoppedUntilTheBikeWasOff() {
        var r = AutoRide()
        _ = run(&r, 0...100, linked: true, kmh: 60)
        r.stopByHand()
        XCTAssertEqual(run(&r, 101...200, linked: true, kmh: 60), [])
        _ = run(&r, 201...202, linked: false, kmh: 0)
        XCTAssertEqual(run(&r, 203...213, linked: true, kmh: 60), ["213 start"])
    }

    func testByHandWithoutABikeEndsByHandOnly() {
        var r = AutoRide()
        r.startByHand()
        XCTAssertEqual(run(&r, 0...5000, linked: false, kmh: 50), [])
        XCTAssertEqual(r.state, .recording)
    }

    func testARideOpenWhenTheAppWasEnded() {
        var r = AutoRide(openRideLastSeen: 1000, kmh: 0)
        XCTAssertEqual(r.step(now: 1300, linked: true, kmh: 0, auto: true, stopMinutes: 15), [.resume])
        r = AutoRide(openRideLastSeen: 1000, kmh: 0)
        XCTAssertEqual(r.step(now: 90_000, linked: false, kmh: nil, auto: true, stopMinutes: 15), [.finish])
    }

    func testLineRoundTrip() {
        var s = RideSample(time: 1_790_000_000.5)
        s.latitude = 47.612345
        s.longitude = 11.345678
        s.kmh = 87.5
        s.rpm = 5200
        s.leanDeg = -32.1
        XCTAssertEqual(RideSample(line: s.line), s)
        XCTAssertEqual(RideSample.parse(RideSample.header + "\n" + s.line + "\n1790000001.5;47.6"), [s])
    }

    func testDistance() {
        func at(_ t: Double, _ lat: Double?, _ kmh: Double?, acc: Double = 5) -> RideSample {
            var s = RideSample(time: t)
            s.latitude = lat
            s.longitude = lat == nil ? nil : 11
            s.accuracyM = lat == nil ? nil : acc
            s.kmh = kmh
            return s
        }
        // 11.1 m a second northwards with a tunnel of 20 s in it, 40 km/h all the way
        var m = RideMeter(RideSummary(id: "a", start: 0))
        for t in 0...100 { m.add(at(Double(t), (40...60).contains(t) ? nil : 48 + Double(t) * 0.0001, 40)) }
        XCTAssertEqual(m.summary.distanceM, 1112, accuracy: 8)
        XCTAssertEqual(m.summary.activeS, 100, accuracy: 0.1)
        XCTAssertEqual(m.summary.averageKmh ?? 0, 40, accuracy: 0.5)
        XCTAssertTrue(m.summary.worthKeeping)
        // ten minutes at the pump count neither as time nor as distance
        let before = m.summary
        m.add(at(700, 48.01, 0))
        XCTAssertEqual(m.summary.activeS, before.activeS)
        XCTAssertEqual(m.summary.distanceM, before.distanceM, accuracy: 1)
        // a jump of the position is no distance
        m.add(at(701, 48.5, 0))
        XCTAssertEqual(m.summary.distanceM, before.distanceM, accuracy: 1)
    }

    func testRolledAcrossTheYard() {
        var m = RideMeter(RideSummary(id: "a", start: 0))
        for t in 0...30 {
            var s = RideSample(time: Double(t))
            s.kmh = 6
            m.add(s)
        }
        XCTAssertFalse(m.summary.worthKeeping)
    }

    func testGpx() {
        var a = RideSample(time: 0), b = RideSample(time: 1000)
        a.latitude = 48; a.longitude = 11; b.latitude = 48.1; b.longitude = 11.1
        let x = RideGpx.write([a, RideSample(time: 1), b], name: "A & B")
        XCTAssertTrue(x.contains("<name>A &amp; B</name>"))
        XCTAssertEqual(x.components(separatedBy: "<trkpt").count, 3)
        XCTAssertEqual(x.components(separatedBy: "<trkseg>").count, 3)
        XCTAssertTrue(x.contains("1970-01-01T00:16:40Z"))
    }
}
