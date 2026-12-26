import Combine
import CoreLocation
import Foundation
import KawaNavCore
import UIKit

/// Records rides, by itself: iOS wakes the app when the bike's Bluetooth appears (ignition on),
/// `AutoRide` decides from the bike's speed when a ride starts, waits and ends, and once a second the
/// bike's values and the phone's position are written down. The GPS runs only while the engine does.
/// Nothing leaves the phone. Main thread only.
final class RideRecorder: NSObject, ObservableObject {
    private static let autoKey = "rideAuto", stopKey = "rideStopMinutes", askedKey = "askedAlways"
    /// Like Android: no recording with less charge than this, unless charging.
    private static let minBattery: Float = 0.10

    @Published var auto = UserDefaults.standard.object(forKey: RideRecorder.autoKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(auto, forKey: RideRecorder.autoKey) }
    }
    /// Minutes with the ignition off after which a ride is over.
    @Published var stopMinutes = UserDefaults.standard.object(forKey: RideRecorder.stopKey) as? Int ?? AutoRide.defaultStop {
        didSet { UserDefaults.standard.set(stopMinutes, forKey: RideRecorder.stopKey) }
    }
    @Published private(set) var state = AutoRide.State.idle
    /// The ride being recorded.
    @Published private(set) var current: RideSummary?
    /// The finished rides, the newest first.
    @Published private(set) var rides: [RideSummary] = []
    @Published private(set) var authorization: CLAuthorizationStatus = .notDetermined

    private let bike: BikeSession
    private let store = RideStore()
    private let manager = CLLocationManager()
    private var policy = AutoRide()
    private var meter: RideMeter?
    private var fix: CLLocation?
    private var locating = false
    private var savedAt = 0.0
    /// The seconds before a ride is known to be one: they belong to it.
    private var before: [RideSample] = []

    init(bike: BikeSession) {
        self.bike = bike
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.activityType = .automotiveNavigation
        manager.pausesLocationUpdatesAutomatically = false
        authorization = manager.authorizationStatus
        if BikeSession.demo {
            loadDemo()
            return
        }
        rides = store.list()
        takeOver()
    }

    /// A ride that was open when the app was ended goes on, or is closed at the next tick.
    private func takeOver() {
        for ride in rides where !ride.done {
            rides.removeAll { $0.id == ride.id }
            let samples = store.samples(ride.id)
            guard let last = samples.last else {
                store.delete(ride.id)
                continue
            }
            let read = RideMeter(ride, samples: samples)
            guard meter == nil, store.open(ride.id) else {
                // an older one, or the phone is full: closed as it is
                var over = read.summary
                over.done = true
                store.save(over)
                rides.append(over)
                rides.sort { $0.start > $1.start }
                continue
            }
            meter = read
            policy = AutoRide(openRideLastSeen: last.time, kmh: last.speed ?? 0)
            show()
        }
    }

    // MARK: once a second

    func tick() {
        if BikeSession.demo { return }
        let now = Date().timeIntervalSince1970
        let linked = bike.talking
        if state != .idle && batteryLow { stop() }
        let speed = bike.live.speedKmh ?? freshFix.flatMap { $0.speed >= 0 ? $0.speed * 3.6 : nil }

        for event in policy.step(now: now, linked: linked, kmh: speed, auto: auto && !batteryLow, stopMinutes: stopMinutes) {
            switch event {
            case .start: begin(now, byHand: false)
            case .finish: finish()
            case .wait: save(now)
            case .resume: break
            }
        }
        locate(policy.state == .recording || policy.droppedWhileMoving
            || (auto && linked && (bike.live.rpm ?? 0) > 0))

        let s = sample(now, linked: linked)
        switch policy.state {
        case .idle:
            before.append(s)
            before.removeAll { now - $0.time > AutoRide.startAfterS + 1 }
        case .recording:
            record(s)
        case .waiting:
            if policy.droppedWhileMoving && s.position != nil { record(s) }
        }
        show()
    }

    private func sample(_ now: Double, linked: Bool) -> RideSample {
        var s = RideSample(time: now)
        if let f = freshFix {
            s.latitude = f.coordinate.latitude
            s.longitude = f.coordinate.longitude
            s.accuracyM = f.horizontalAccuracy
            if f.verticalAccuracy > 0 { s.altitudeM = f.altitude }
            if f.speed >= 0 { s.gpsKmh = f.speed * 3.6 }
        }
        if linked {
            let l = bike.live
            s.kmh = l.speedKmh
            s.rpm = l.rpm
            s.gear = l.gear
            s.throttlePct = l.throttlePct
            s.leanDeg = l.leanDeg
            s.waterC = l.waterC
        }
        return s
    }

    private var freshFix: CLLocation? {
        fix.flatMap { -$0.timestamp.timeIntervalSinceNow <= 5 ? $0 : nil }
    }

    private var batteryLow: Bool {
        let d = UIDevice.current
        return d.batteryLevel >= 0 && d.batteryLevel <= RideRecorder.minBattery && d.batteryState == .unplugged
    }

    // MARK: start and end

    /// Starts a ride by hand, with or without the bike.
    func start() {
        guard state == .idle, !BikeSession.demo else { return }
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        before.removeAll()
        policy.startByHand()
        begin(Date().timeIntervalSince1970, byHand: true)
        show()
    }

    /// Ends the ride now; the next one starts by itself only after the bike has been off.
    func stop() {
        guard state != .idle, !BikeSession.demo else { return }
        policy.stopByHand()
        finish()
        show()
    }

    private func begin(_ now: Double, byHand: Bool) {
        let first = byHand ? now : before.first { ($0.speed ?? 0) >= AutoRide.movingKmh }?.time ?? now
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyyMMdd-HHmmss"
        let ride = RideSummary(id: format.string(from: Date(timeIntervalSince1970: first)), start: first, byHand: byHand)
        guard store.open(ride.id) else {
            bike.log("Ride: no room to record")
            policy.stopByHand()
            return
        }
        meter = RideMeter(ride)
        before.filter { $0.time >= first }.forEach(record)
        before.removeAll()
        save(now)
        bike.log("Ride: recording started " + (byHand ? "by hand" : "by itself"))
    }

    private func record(_ s: RideSample) {
        guard meter != nil else { return }
        meter?.add(s)
        store.append(s)
        if s.time - savedAt >= 10 { save(s.time) }
    }

    private func save(_ now: Double) {
        savedAt = now
        if let m = meter { store.save(m.summary) }
    }

    private func finish() {
        guard var ride = meter?.summary else { return }
        meter = nil
        store.close()
        ride.done = true
        if ride.worthKeeping {
            store.save(ride)
            rides.insert(ride, at: 0)
        } else {
            store.delete(ride.id)
        }
        bike.log("Ride: finished, \(Int(ride.distanceM)) m" + (ride.worthKeeping ? "" : ", not kept"))
    }

    private func show() {
        if state != policy.state { state = policy.state }
        if current != meter?.summary { current = meter?.summary }
    }

    func delete(_ ride: RideSummary) {
        rides.removeAll { $0.id == ride.id }
        if !BikeSession.demo { store.delete(ride.id) }
    }

    /// The ride's seconds; reads a file, so away from the main thread.
    func samples(_ ride: RideSummary) async -> [RideSample] {
        if BikeSession.demo { return RideRecorder.demoSamples(ride) }
        let store = store
        return await Task.detached { store.samples(ride.id) }.value
    }

    // MARK: position

    private func locate(_ on: Bool) {
        guard on != locating else { return }
        locating = on
        if on {
            manager.allowsBackgroundLocationUpdates = true
            manager.startUpdatingLocation()
        } else {
            manager.stopUpdatingLocation()
            manager.allowsBackgroundLocationUpdates = false
            fix = nil
        }
    }

    /// Without "Always", iOS gives no position to an app it woke in the pocket: rides then have no track.
    var needsAlways: Bool { auto && authorization != .authorizedAlways }

    func askForAlways() {
        let asked = UserDefaults.standard.bool(forKey: RideRecorder.askedKey)
        if authorization == .notDetermined || (authorization == .authorizedWhenInUse && !asked) {
            if authorization == .authorizedWhenInUse { UserDefaults.standard.set(true, forKey: RideRecorder.askedKey) }
            manager.requestAlwaysAuthorization()
        } else if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url) // iOS asks once only
        }
    }

    // MARK: demo

    private func loadDemo() {
        authorization = .authorizedAlways
        let day = 86_400.0, today = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        for (i, (ago, hour, minutes)) in [(1.0, 17.5, 96.0), (3, 10.2, 184), (8, 18.1, 47)].enumerated() {
            let start = today - ago * day + hour * 3600
            var m = RideMeter(RideSummary(id: "demo\(i)", start: start))
            RideRecorder.demoRoute(start: start, minutes: minutes).forEach { m.add($0) }
            var s = m.summary
            s.done = true
            rides.append(s)
        }
    }

    private static func demoSamples(_ ride: RideSummary) -> [RideSample] {
        demoRoute(start: ride.start, minutes: (ride.end - ride.start) / 60)
    }

    /// A winding loop that is nobody's ride.
    private static func demoRoute(start: Double, minutes: Double) -> [RideSample] {
        let n = Int(minutes * 12)
        return (0...n).map { i in
            let a = Double(i) / Double(n) * 2 * .pi, r = minutes / 1000 * (1 + 0.22 * sin(2 * a + 1) + 0.13 * sin(3 * a)
                + 0.05 * sin(7 * a + 2) + 0.022 * sin(16 * a) + 0.012 * sin(37 * a + 1))
            var s = RideSample(time: start + Double(i) * 5)
            s.latitude = 47.62 + r * sin(a)
            s.longitude = 11.34 + r * 1.48 * cos(a)
            s.kmh = 68 + 34 * sin(9 * a)
            s.rpm = 4600 + Int(2600 * sin(9 * a))
            s.leanDeg = 38 * sin(23 * a)
            return s
        }
    }
}

extension RideRecorder: CLLocationManagerDelegate {

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if !BikeSession.demo { authorization = manager.authorizationStatus }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        if let last = locations.last, last.horizontalAccuracy >= 0 { fix = last }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
