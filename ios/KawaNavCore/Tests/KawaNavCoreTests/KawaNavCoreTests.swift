import XCTest
@testable import KawaNavCore

/// The same frames and values as the Android app's `KawaProtocolTest` and `BikeFramesTest`: both
/// apps have to put the same bytes on the wire and read the same numbers out of them.
final class KawaProtocolTests: XCTestCase {

    func hex(_ b: [UInt8]) -> String {
        KawaProtocol.hex(b, separator: "").lowercased()
    }

    func testNavigationFramesFromProtocolDoc() {
        XCTAssertEqual(hex(KawaProtocol.naviFrame(flag: 0, turn: 2, unit: 1, distance: 250)),
                       "140800ffff057000ffffffffff10ff0571020000faffffffffffffffffffffffffffff")
        XCTAssertEqual(hex(KawaProtocol.naviFrame(turn: 1, metres: 80)),
                       "140800ffff057000ffffffffff10ff057101000050ffffffffffffffffffffffffffff")
        XCTAssertEqual(hex(KawaProtocol.naviFrame(turn: 31, metres: 400)),
                       "140800ffff057000ffffffffff10ff05711f000190ffffffffffffffffffffffffffff")
        XCTAssertEqual(hex(KawaProtocol.clearFrame()),
                       "140800ffff057030fffffffffff0ff0571ff000000ffffffffffffffffffffffffffff")
    }

    func testReadRequests() {
        XCTAssertEqual(hex(KawaProtocol.generalSettingsRead()), "1b0c00ffff050a00ffffffffffffff")
        XCTAssertEqual(hex(KawaProtocol.vehicleSettingsRead()), "482a00ffff050900" + String(repeating: "ff", count: 37))
        XCTAssertEqual(hex(KawaProtocol.serviceIndicatorRead()),
                       "1e2a01ffff050c00ffffffffffffff050d00ffffffffffffff050e00" + String(repeating: "ff", count: 17))
        XCTAssertEqual(KawaProtocol.readRequest(0x41), [0x41, 0, 0])
    }

    func testPhoneNameLikeRideology() {
        XCTAssertEqual(hex(KawaProtocol.phoneNameFrame("HomeAssistant")),
                       "0b2000ffff0501486f6d654173736905027374616e7400000000000000000000000000")
        // cut at a whole character, never inside one
        XCTAssertEqual(KawaProtocol.phoneName(String(repeating: "ä", count: 20)).count, 24)
        XCTAssertEqual(KawaProtocol.phoneName(String(repeating: "€", count: 9)).count, 24)
        XCTAssertEqual(KawaProtocol.phoneName("a" + String(repeating: "€", count: 9)).count, 22)
    }

    func testStartupOrderIsReadOnly() {
        let ids = KawaProtocol.startup().map { String($0.id, radix: 16, uppercase: true) }
        XCTAssertEqual(ids, ["3", "40", "1A", "1D", "47", "41", "1B", "48", "1E", "45"])
    }

    func testStatusIcons() {
        XCTAssertEqual(hex(KawaProtocol.meterIndicationFrame(battery: 3, headset: 1)), "130c00ffff05003010ffffffffffff")
        XCTAssertEqual(KawaProtocol.batteryLevel(percent: 0), KawaProtocol.batteryNone)
        XCTAssertEqual(KawaProtocol.batteryLevel(percent: 10), 0)
        XCTAssertEqual(KawaProtocol.batteryLevel(percent: 30), 1)
        XCTAssertEqual(KawaProtocol.batteryLevel(percent: 70), 2)
        XCTAssertEqual(KawaProtocol.batteryLevel(percent: 71), 3)
        XCTAssertEqual(KawaProtocol.batteryLevel(percent: 71, charging: true), 10)
        XCTAssertEqual(KawaProtocol.batteryLevel(percent: 0, charging: true), KawaProtocol.batteryNone)
    }

    func testOlderDash() {
        let access = "00001800-0000-1000-8000-00805f9b34fb"
        XCTAssertTrue(KawaProtocol.olderDash(services: [access, "5d0994f1-26c6-4af0-9b30-a691d0f19ee1"]))
        XCTAssertTrue(KawaProtocol.olderDash(services: ["8C541DD9-7FAA-4045-A1B9-749E25DD7114"]))
        XCTAssertFalse(KawaProtocol.olderDash(services: [access, KawaProtocol.service]))
        XCTAssertFalse(KawaProtocol.olderDash(services: [access]))
        XCTAssertFalse(KawaProtocol.olderDash(services: []))
    }

    func testHexRoundTrip() {
        XCTAssertEqual(KawaProtocol.parseHex("14 08 00 ff") ?? [], [0x14, 0x08, 0x00, 0xFF])
        XCTAssertEqual(KawaProtocol.parseHex("140800FF") ?? [], [0x14, 0x08, 0x00, 0xFF])
        XCTAssertNil(KawaProtocol.parseHex("140"))
        XCTAssertNil(KawaProtocol.parseHex(""))
    }

    func testTurnNamesMatchTheWireIds() {
        XCTAssertEqual(KawaProtocol.turnNames.count, 56)
        XCTAssertEqual(KawaProtocol.turnNames[18], "Rbt CW exit 1")
        XCTAssertEqual(KawaProtocol.turnNames[30], "Rbt CCW exit 1")
        XCTAssertEqual(KawaProtocol.turnNames[KawaProtocol.turnDeparture], "Departure")
        XCTAssertEqual(KawaProtocol.turnNames[KawaProtocol.turnDestination], "Destination")
        XCTAssertEqual(KawaProtocol.turnNames[44], "Waypoint 1")
    }
}

final class BikeFramesTests: XCTestCase {
    static let z500_03 = "03207a030002714d4c35455235303002724641444135353535027338ffffffffffffff"
    static let z500_1A = "1a0c7e1a00ffffffffffffffffffff"
    static let z500_40 = "40207c40000511fc77d417ffffffffffffffffffffffffffffffffffffffffffffffff"
    static let z500_41 = "41528641000514000000000000009e" + String(repeating: "ff", count: 70)
    static let z500_45 = "4534a4ffffffffffffffffffffffff05175000004c00000000" + String(repeating: "ff", count: 30)

    func hx(_ s: String) -> [UInt8] {
        KawaProtocol.parseHex(s)!
    }

    func blank(_ id: Int, _ length: Int) -> [UInt8] {
        var v = [UInt8](repeating: 0xFF, count: length)
        v[0] = UInt8(id)
        v[1] = UInt8(length - 3)
        v[2] = 0
        return v
    }

    func put(_ v: inout [UInt8], _ at: Int, _ bytes: [UInt8]) {
        for (i, b) in bytes.enumerated() { v[at + i] = b }
    }

    /// 0x40 config with chosen nibbles in bytes 9, 10 and 11.
    func infoConfig(_ b9: UInt8, _ b10: UInt8, _ b11: UInt8) -> [UInt8] {
        var v = blank(0x40, 35)
        put(&v, 5, [0x05, 0x11, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        put(&v, 9, [b9, b10, b11])
        put(&v, 14, [0x01]) // "ready": no retry
        return v
    }

    /// A 0x4A frame: speed 100, rpm 4000, gear 3, throttle byte 255, lean 640.
    func telemetryFrame() -> [UInt8] {
        var v = blank(0x4A, 55)
        put(&v, 5, [0x05, 0x15, 0x27, 0x10, 0x00, 0x64, 0x0F, 0xA0, 0x03, 0xFF])
        put(&v, 15, [0x05, 0x16, 0x00, 0xC8, 0x02, 0x80, 0x00, 0xFF, 0xFF, 0x21])
        return v
    }

    func telemetry(_ config: [UInt8]?, _ frame: [UInt8]) -> BikeFrames.Telemetry? {
        var d = BikeFrames.Decoder()
        if let config { _ = d.decode(config) }
        if case .telemetry(let t)? = d.decode(frame) { return t }
        return nil
    }

    func testModelInfoZ500() {
        var d = BikeFrames.Decoder()
        guard case .modelInfo(let m)? = d.decode(hx(Self.z500_03)) else { return XCTFail("not a model info") }
        XCTAssertEqual(m.model, "ML5ER500")
        XCTAssertEqual(m.vin, "ML5ER500FADA55558")
    }

    func testCapabilitiesZ500HasNoTurnByTurn() {
        var d = BikeFrames.Decoder()
        guard case .generalCaps(let c)? = d.decode(hx(Self.z500_1A)) else { return XCTFail("not capabilities") }
        // every field all ones: the dash says it shows neither arrows nor icons
        XCTAssertTrue(c.valid)
        XCTAssertFalse(c.turnByTurn)
        XCTAssertFalse(c.statusIcons)
        XCTAssertFalse(BikeFrames.GeneralCaps.allowed(c) { $0.turnByTurn })
        // no capability frame yet: nothing is known about the dash, so the frames keep going out
        XCTAssertTrue(BikeFrames.GeneralCaps.allowed(nil) { $0.turnByTurn })
    }

    func testCapabilitiesStillBeingPrepared() {
        var v = blank(0x1A, 15)
        put(&v, 5, [0x05, 0x0B, 0x00, 0x00, 0x00, 0x00, 0x00, 0xF0, 0x00, 0x00]) // bit 0 of byte 14 clear
        var d = BikeFrames.Decoder()
        guard case .generalCaps(let c)? = d.decode(v) else { return XCTFail("not capabilities") }
        XCTAssertFalse(c.valid)
        XCTAssertTrue(BikeFrames.GeneralCaps.allowed(c) { $0.turnByTurn })
    }

    func testCapabilitiesWithoutTurnByTurn() {
        var v = blank(0x1A, 15)
        put(&v, 5, [0x05, 0x0B, 0x00, 0x00, 0x00, 0x00, 0x00, 0xF0, 0x00, 0x01])
        var d = BikeFrames.Decoder()
        guard case .generalCaps(let c)? = d.decode(v) else { return XCTFail("not capabilities") }
        XCTAssertTrue(c.valid)
        XCTAssertFalse(c.turnByTurn)
        XCTAssertTrue(c.statusIcons)
        XCTAssertFalse(BikeFrames.GeneralCaps.allowed(c) { $0.turnByTurn })
    }

    func testInfoConfigZ500() {
        var d = BikeFrames.Decoder()
        guard case .infoConfig(let c)? = d.decode(hx(Self.z500_40)) else { return XCTFail("not a config") }
        XCTAssertTrue(c.supported(.ecuBattery))
        XCTAssertTrue(c.supported(.waterTemp))
        XCTAssertTrue(c.supported(.intakeTemp))
        XCTAssertTrue(c.supported(.engineSpeed))
        XCTAssertFalse(c.supported(.oilTemp))
        XCTAssertFalse(c.supported(.odometer))
    }

    func testVehicleInfoZ500() {
        var d = BikeFrames.Decoder()
        _ = d.decode(hx(Self.z500_40))
        guard case .vehicleInfo(let v)? = d.decode(hx(Self.z500_41)) else { return XCTFail("not a vehicle info") }
        XCTAssertEqual(v.ecuBatteryV ?? 0, 12.34375, accuracy: 1e-9)
        XCTAssertNil(v.meterBatteryV)
        XCTAssertNil(v.odometerKm)
        XCTAssertNil(v.fuelBars)
        XCTAssertNil(v.rangeKm)
        XCTAssertNil(v.lowFuel)
    }

    func testVehicleInfoValues() {
        var v = blank(0x41, 85)
        put(&v, 25, [0x05, 0x13, 0x00, 0x20, 0xF9, 0x04, 0xFF, 0x00, 0xC0, 0x7E]) // odometer 8441, 4 bars, 19.2 km/L, 12.6 V
        put(&v, 45, [0x05, 0x15, 0x00, 0xA8, 0xFF, 0xFF, 0x13, 0x5F, 0xFF, 0xFF]) // range 168 km, 4959 min
        var d = BikeFrames.Decoder()
        guard case .vehicleInfo(let i)? = d.decode(v) else { return XCTFail("not a vehicle info") }
        XCTAssertEqual(i.odometerKm, 8441)
        XCTAssertEqual(i.fuelBars, 4)
        XCTAssertEqual(i.avgMileageKmL ?? 0, 19.2, accuracy: 1e-9)
        XCTAssertEqual(i.meterBatteryV ?? 0, 12.6, accuracy: 1e-9)
        XCTAssertEqual(i.rangeKm, 168)
        XCTAssertEqual(i.totalTimeMin, 4959)
        XCTAssertNil(i.tripAKm) // its block is absent
    }

    func testLogExtZ500() {
        var d = BikeFrames.Decoder()
        _ = d.decode(hx(Self.z500_40))
        guard case .logExt(let e)? = d.decode(hx(Self.z500_45)) else { return XCTFail("not a log ext") }
        XCTAssertEqual(e.waterC, 40)
        XCTAssertEqual(e.intakeC, 36)
        XCTAssertNil(e.oilC)
        XCTAssertNil(e.odometerKm)
    }

    func testTemperaturesWaitForTheConfig() {
        var d = BikeFrames.Decoder()
        guard case .logExt(let early)? = d.decode(hx(Self.z500_45)) else { return XCTFail("not a log ext") }
        XCTAssertNil(early.waterC)
        XCTAssertNil(early.oilC)
    }

    func testTelemetryScalingFromNibbles() {
        // speed nibble 1 (raw 9 bit), rpm nibble 0 (15 bit), throttle nibble 1, acceleration nibble 1, lean nibble 0
        guard let t = telemetry(infoConfig(0x04, 0x05, 0x00), telemetryFrame()) else { return XCTFail("no telemetry") }
        XCTAssertEqual(t.speedKmh ?? 0, 100.0, accuracy: 1e-9)
        XCTAssertEqual(t.rpm, 4000)
        XCTAssertEqual(t.gear, 3)
        XCTAssertEqual(t.throttlePct ?? 0, 100.0, accuracy: 1e-6)
        XCTAssertEqual(t.accelG ?? 0, 2.0, accuracy: 1e-9)
        XCTAssertEqual(t.leanDeg ?? 0, 25.0, accuracy: 1e-9)
    }

    func testTelemetryOtherScalings() {
        guard let t = telemetry(infoConfig(0x01, 0x00, 0x00), telemetryFrame()) else { return XCTFail("no telemetry") }
        XCTAssertEqual(t.speedKmh ?? 0, 100 * 0.01220703125, accuracy: 1e-9)
        XCTAssertEqual(t.rpm, 1000)
        XCTAssertNil(t.throttlePct) // mode 0 counts to 128: FF is "no value", not 199 %
        XCTAssertEqual(t.accelG ?? 0, 0.0, accuracy: 1e-9)
    }

    /// Block 85: a Z900 2026 went 00, 01 for a second, 00 as a button was pressed.
    func testCruiseControl() throws {
        var v = blank(0x4A, 95)
        XCTAssertNil(telemetry(nil, v)?.cruiseReady)
        put(&v, 85, [0x02, 0x2A, 0x00])
        XCTAssertEqual(telemetry(nil, v)?.cruiseReady, false)
        put(&v, 87, [0x01])
        XCTAssertEqual(telemetry(nil, v)?.cruiseReady, true)
        XCTAssertEqual(telemetry(nil, v)?.cruiseWorking, false)
        put(&v, 87, [0x03])
        XCTAssertEqual(telemetry(nil, v)?.cruiseWorking, true)
        XCTAssertNil(telemetry(nil, telemetryFrame())?.cruiseReady, "a shorter frame")
    }

    func testTelemetryAbsentValues() {
        guard let t = telemetry(infoConfig(0x0F, 0xFF, 0xFF), telemetryFrame()) else { return XCTFail("no telemetry") }
        XCTAssertNil(t.speedKmh)
        XCTAssertNil(t.rpm)
        XCTAssertNil(t.gear)
        XCTAssertNil(t.throttlePct)
        XCTAssertNil(t.accelG)
        XCTAssertNil(t.leanDeg)
    }

    func testTelemetryWithoutConfigShowsNoScaledValue() {
        guard let t = telemetry(nil, telemetryFrame()) else { return XCTFail("no telemetry") }
        XCTAssertNil(t.speedKmh)
        XCTAssertNil(t.rpm)
        XCTAssertEqual(t.gear, 3)
    }

    func testShortRidingLogFrameIsDropped() {
        var d = BikeFrames.Decoder()
        XCTAssertNil(d.decode(Array(telemetryFrame().prefix(20))))
        XCTAssertNil(d.decode([]))
    }

    func testAckConfirms() {
        XCTAssertTrue(BikeFrames.Ack.confirms(hx("200c15140000"), type: 0x14))
        XCTAssertFalse(BikeFrames.Ack.confirms(hx("200c15130000"), type: 0x14))
        XCTAssertFalse(BikeFrames.Ack.confirms(hx("410c15140000"), type: 0x14))
    }
}

final class DashArbiterTests: XCTestCase {

    func testNothingWithoutNavigation() {
        XCTAssertNil(DashArbiter.decide(.init()))
        XCTAssertNil(DashArbiter.decide(.init(nav: .init(turn: KawaProtocol.turnNone, distanceM: 100))))
    }

    func testNavigationRoundsLikeRideology() {
        XCTAssertEqual(DashArbiter.decide(.init(nav: .init(turn: 1, distanceM: 254))),
                       DashArbiter.Output(turn: 1, distanceM: 250, source: "Nav"))
        XCTAssertEqual(DashArbiter.roundDistance(9.4), 9)
        XCTAssertEqual(DashArbiter.roundDistance(15), 20)
        XCTAssertEqual(DashArbiter.roundDistance(1234), 1230)
    }

    func testArrivalShowsTheFlag() {
        let out = DashArbiter.decide(.init(nav: .init(turn: 2, distanceM: 12, arrived: true)))
        XCTAssertEqual(out?.turn, KawaProtocol.turnDestination)
        XCTAssertEqual(out?.distanceM, 0)
    }

    func testPhoneBatteryKeepsThePlausibleReading() {
        var b = PhoneBattery()
        XCTAssertNil(b.percent)
        XCTAssertFalse(b.accept(0, now: 0))
        XCTAssertTrue(b.accept(80, now: 0))
        XCTAssertFalse(b.accept(40, now: 5)) // no battery loses 40 points in five seconds
        XCTAssertEqual(b.percent, 80)
        XCTAssertTrue(b.accept(40, now: 60))
        XCTAssertFalse(b.accept(101, now: 61))
        XCTAssertEqual(b.percent, 40)
    }
}

final class BikeRequestsTests: XCTestCase {

    final class FakeIo: BikeRequestsIo {
        var time: TimeInterval = 0
        var sent: [[UInt8]] = []
        var connected = true
        var timers: [(at: TimeInterval, id: Int, work: () -> Void)] = []
        var nextId = 0

        func send(_ frame: [UInt8], label: String) -> Bool {
            if connected { sent.append(frame) }
            return connected
        }

        func now() -> TimeInterval { time }

        func schedule(after delay: TimeInterval, _ work: @escaping () -> Void) -> () -> Void {
            nextId += 1
            let id = nextId
            timers.append((time + delay, id, work))
            return { [weak self] in self?.timers.removeAll { $0.id == id } }
        }

        func log(_ line: String) {}

        /// Moves the clock on, running the timers that come due, in order.
        func advance(_ seconds: TimeInterval) {
            let end = time + seconds
            while let next = timers.filter({ $0.at <= end }).min(by: { $0.at < $1.at }) {
                timers.removeAll { $0.id == next.id }
                time = max(time, next.at)
                next.work()
            }
            time = end
        }
    }

    func request(_ id: UInt8, _ expect: BikeRequests.Expect = .dataOrAck, done: BikeRequests.Done? = nil) -> BikeRequests.Request {
        BikeRequests.Request(frame: [id, 0, 0], label: "test", expect: expect, priority: .startup, done: done)
    }

    func testOneAtATimeWithAGap() {
        let io = FakeIo()
        let q = BikeRequests(io: io)
        q.submit(request(0x40))
        q.submit(request(0x41))
        XCTAssertEqual(io.sent.count, 1)
        q.onFrame([0x40, 0x20, 0x01])
        XCTAssertEqual(io.sent.count, 1) // the gap first
        io.advance(BikeRequests.gap)
        XCTAssertEqual(io.sent.map { $0[0] }, [0x40, 0x41])
        q.onFrame([0x20, 0x0C, 0x01, 0x41, 0x00])
        XCTAssertTrue(q.idle)
    }

    func testRetriesThenGivesUp() {
        let io = FakeIo()
        let q = BikeRequests(io: io)
        var outcome: Bool?
        q.submit(request(0x40) { _, ok, _ in outcome = ok })
        io.advance(BikeRequests.timeout * 3 + 1)
        XCTAssertEqual(io.sent.count, BikeRequests.maxTries)
        XCTAssertEqual(outcome, false)
        XCTAssertTrue(q.idle)
    }

    func testRejectedTypeIsUnsupportedUntilItsFrameArrives() {
        let io = FakeIo()
        let q = BikeRequests(io: io)
        q.submit(request(0x1E))
        q.onFrame([0x20, 0x2A, 0x15, 0x1E, 0x01])
        XCTAssertTrue(q.unsupported(0x1E))
        q.onFrame([0x1E, 0x2A, 0x16])
        XCTAssertFalse(q.unsupported(0x1E))
    }

    func testNotConnectedFailsAtOnce() {
        let io = FakeIo()
        io.connected = false
        let q = BikeRequests(io: io)
        var outcome: Bool?
        q.submit(request(0x40) { _, ok, _ in outcome = ok })
        XCTAssertEqual(outcome, false)
    }

    func testSubmitIfIdleSkipsADuplicate() {
        let io = FakeIo()
        let q = BikeRequests(io: io)
        XCTAssertTrue(q.submitIfIdle(request(0x41)))
        XCTAssertFalse(q.submitIfIdle(request(0x41)))
    }
}

final class RouteGuideTests: XCTestCase {
    /// A point `north` and `east` metres from a place near Bormio.
    func p(_ east: Double, _ north: Double) -> Coordinate {
        let lat = 46.47 + north / 111_320
        return Coordinate(latitude: lat, longitude: 10.37 + east / (111_320 * cos(46.47 * .pi / 180)))
    }

    /// 300 m north, right turn, 200 m east, left turn, 100 m north.
    func lShape() -> RouteGuide {
        RouteGuide(steps: [
            RouteStep(path: [], instruction: ""),
            RouteStep(path: [p(0, 0), p(0, 150), p(0, 300)], instruction: "Turn right onto Via Roma"),
            RouteStep(path: [p(0, 300), p(200, 300)], instruction: "Turn left"),
            RouteStep(path: [p(200, 300), p(200, 400)], instruction: "Arrive at the destination"),
        ])
    }

    func testAngles() {
        XCTAssertEqual(Geo.angleDiff(350, 10), 20, accuracy: 1e-9)
        XCTAssertEqual(Geo.angleDiff(10, 350), -20, accuracy: 1e-9)
        XCTAssertEqual(Geo.bearing(p(0, 0), p(0, 100)), 0, accuracy: 0.1)
        XCTAssertEqual(Geo.bearing(p(0, 0), p(100, 0)), 90, accuracy: 0.1)
        XCTAssertEqual(Geo.distance(p(0, 0), p(300, 400)), 500, accuracy: 1)
    }

    func testTurnIdsFromTheAngle() {
        XCTAssertEqual(RouteGuide.turn(angle: 10), 0)
        XCTAssertEqual(RouteGuide.turn(angle: -40), 5)
        XCTAssertEqual(RouteGuide.turn(angle: 40), 6)
        XCTAssertEqual(RouteGuide.turn(angle: -90), 1)
        XCTAssertEqual(RouteGuide.turn(angle: 90), 2)
        XCTAssertEqual(RouteGuide.turn(angle: -140), 3)
        XCTAssertEqual(RouteGuide.turn(angle: 140), 4)
        XCTAssertEqual(RouteGuide.turn(angle: 175), 7)
        XCTAssertEqual(RouteGuide.turn(angle: 175, leftHandTraffic: true), 8)
    }

    func testManeuversOfAnLShapedRoute() {
        let g = lShape()
        XCTAssertEqual(g.length, 600, accuracy: 2)
        XCTAssertEqual(g.maneuvers.map { $0.turn }, [2, 1, KawaProtocol.turnDestination])
        XCTAssertEqual(g.maneuvers[0].at, 300, accuracy: 1)
        XCTAssertEqual(g.maneuvers[0].instruction, "Turn right onto Via Roma")
        XCTAssertEqual(g.maneuvers[1].at, 500, accuracy: 1)
    }

    func testProgressAlongTheRoute() {
        var g = lShape()
        var s = g.progress(at: p(3, 100))
        XCTAssertEqual(s.alongM, 100, accuracy: 1)
        XCTAssertEqual(s.offRouteM, 3, accuracy: 0.5)
        XCTAssertEqual(s.next?.turn, 2)
        XCTAssertEqual(s.distanceToNextM, 200, accuracy: 1)
        XCTAssertEqual(s.remainingM, 500, accuracy: 2)
        XCTAssertFalse(s.arrived)

        s = g.progress(at: p(50, 300))
        XCTAssertEqual(s.next?.turn, 1)
        XCTAssertEqual(s.distanceToNextM, 150, accuracy: 1)

        s = g.progress(at: p(200, 390))
        XCTAssertEqual(s.next?.turn, KawaProtocol.turnDestination)
        XCTAssertTrue(s.arrived)
    }

    func testOffRoute() {
        var g = lShape()
        let s = g.progress(at: p(-120, 100))
        XCTAssertEqual(s.offRouteM, 120, accuracy: 1)
        XCTAssertFalse(s.arrived)
    }

    func testEmptyRoute() {
        var g = RouteGuide(steps: [])
        XCTAssertTrue(g.maneuvers.isEmpty)
        XCTAssertTrue(g.progress(at: p(0, 0)).arrived)
    }

    func testRoundaboutExitFromTheSentence() {
        XCTAssertEqual(RoundaboutText.exit(in: "At the roundabout, take the second exit onto B27"), 2)
        XCTAssertEqual(RoundaboutText.exit(in: "Im Kreisverkehr die dritte Ausfahrt nehmen"), 3)
        XCTAssertEqual(RoundaboutText.exit(in: "Au rond-point, prendre la première sortie"), 1)
        XCTAssertEqual(RoundaboutText.exit(in: "Alla rotonda prendi la quarta uscita"), 4)
        XCTAssertEqual(RoundaboutText.exit(in: "Na rondzie wybierz drugi zjazd"), 2)
        XCTAssertEqual(RoundaboutText.exit(in: "Take exit 5 at the roundabout"), 5)
        XCTAssertNil(RoundaboutText.exit(in: "Turn right onto Second Street"))
        XCTAssertNil(RoundaboutText.exit(in: "Enter the roundabout"))
    }

    func testRoundaboutManeuverUsesTheExitNumber() {
        let steps = [
            RouteStep(path: [p(0, 0), p(0, 300)], instruction: "At the roundabout, take the second exit"),
            RouteStep(path: [p(0, 300), p(0, 600)], instruction: "Arrive"),
        ]
        XCTAssertEqual(RouteGuide(steps: steps).maneuvers.first?.turn, 31)            // anticlockwise, exit 2
        XCTAssertEqual(RouteGuide(steps: steps, leftHandTraffic: true).maneuvers.first?.turn, 19) // clockwise, exit 2
    }
}
