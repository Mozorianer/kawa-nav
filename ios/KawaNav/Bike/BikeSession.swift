import AVFoundation
import Combine
import Foundation
import KawaNavCore
import UIKit

/// The bike's last values, kept so they are there with the ignition off.
struct BikeSnapshot: Codable, Equatable {
    var model: String?
    var odometerKm: Int?
    var rangeKm: Int?
    var fuelBars: Int?
    var batteryV: Double?
    var avgMileageKmL: Double?
    var tripAKm: Double?
    var tripBKm: Double?
    var totalTimeMin: Int?
    var lowFuel: Bool?
    var readAt: Date?
}

/// What is live while the engine runs.
struct BikeLive: Equatable {
    var speedKmh: Double?
    var rpm: Int?
    var gear: Int?
    var throttlePct: Double?
    var leanDeg: Double?
    var waterC: Double?
    var intakeC: Double?
    var cruiseReady: Bool?
    var cruiseWorking: Bool?
}

/// What the dash test shows on the dash.
struct LabDash: Equatable {
    static let lastTurn = 255
    static let walkSeconds = 3

    var on = false
    /// Everything the bike sends goes to the log, not only the changes.
    var everything = false
    var notices: Set<Int> = []
    /// nil: the phone's own.
    var battery: Int?
    var headset: Int?
    var voice = 0
    var recording = 0
    var arrow = false
    var turn = 1
    var metres = 100
    var unit = KawaProtocol.Unit.m
    var flag = KawaProtocol.Flag.navigating
    /// Goes through the symbols by itself; the distance then says which one it is.
    var walking = false
    var text: String?
    var way = DashLab.TextWay.turnText
    /// The test sent a text as the phone's name.
    var named = false
    /// Bytes typed by hand, sent once a second.
    var repeated: [UInt8]?

    var shownDistance: Int { walking ? turn : metres }
    var turnName: String { KawaProtocol.turnNames.indices.contains(turn) ? KawaProtocol.turnNames[turn] : "unknown" }

    var arrowFrame: [UInt8] {
        let frame = KawaProtocol.naviFrame(flag: flag.rawValue, turn: turn, unit: unit.rawValue, distance: shownDistance)
        guard let text, way != .phoneName else { return frame }
        return DashLab.textFrame(text, way: way, turn: frame)
    }
}

/// One connection to the bike: the connect sequence, the decoded values, and the frames that go to
/// the dash every second (arrow) and every five (status icons). What `BridgeService` does on
/// Android, without its recording and settings parts. Main thread only.
final class BikeSession: ObservableObject {
    static let iconsEvery: TimeInterval = 5
    static let infoEvery: TimeInterval = 20
    private static let snapshotKey = "bikeSnapshot"

    @Published private(set) var state: BikeLink.State = .noBike
    @Published private(set) var bikeName: String?
    @Published private(set) var snapshot = BikeSnapshot()
    @Published private(set) var live = BikeLive()
    /// The highest values since the app started or the rider last reset them.
    @Published private(set) var peaks = LivePeaks()
    @Published private(set) var found: [FoundBike] = []
    /// What the dash shows now, nil for nothing.
    @Published private(set) var onDash: DashArbiter.Output?
    /// The dash says it shows no turn-by-turn arrows.
    @Published private(set) var noTurnByTurn = false
    /// The end of the log, for the screen; the file holds all of it.
    @Published private(set) var logLines: [String] = []
    /// What the dash test shows on the dash instead of the navigation.
    @Published var lab = LabDash() { didSet { if lab != oldValue { labChanged(oldValue) } } }
    /// The last thing the dash test sent, and the dash's answer to it.
    @Published private(set) var labSent: String?
    @Published private(set) var labAnswer: String?

    let logFile = LogFile(folder: URL.applicationSupportDirectory.appending(path: "Log"))
    private var labType = -1
    private var labHeard: [Int: [UInt8]] = [:]
    private var labStep = 0

    private let link = BikeLink()
    private lazy var requests = BikeRequests(io: self)
    private var decoder = BikeFrames.Decoder()
    private var battery = PhoneBattery()
    private var iconsAt = Date.distantPast
    private var infoAt = Date.distantPast
    private var cleared = true
    /// The last riding data of this connection.
    private var telemetryAt: Date?
    private let started = Date()

    init() {
        if let data = UserDefaults.standard.data(forKey: BikeSession.snapshotKey),
           let saved = try? JSONDecoder().decode(BikeSnapshot.self, from: data) {
            snapshot = saved
        }
        bikeName = link.bikeName
        logLines = logFile.last(BikeSession.logShown)
        add("KawaNav \(BikeSession.version) started, bike: \(bikeName == nil ? "none paired" : "paired")")
        UIDevice.current.isBatteryMonitoringEnabled = true
        link.delegate = self
        if BikeSession.demo { loadDemo() }
    }

    // MARK: demo

    /// Started with `-demo YES`: sample values instead of a bike, for screenshots and for looking at
    /// the app without a motorcycle next to it. Nothing is sent or saved.
    static let demo = UserDefaults.standard.bool(forKey: "demo")

    private func loadDemo() {
        state = .ready
        bikeName = "Kawasaki Z900"
        snapshot = BikeSnapshot(model: "Z900", odometerKm: 4218, rangeKm: 186, fuelBars: 4, batteryV: 14.1,
                                avgMileageKmL: 19.6, tripAKm: 127.4, tripBKm: 812.0, totalTimeMin: 5230,
                                lowFuel: false, readAt: Date())
        live = BikeLive(speedKmh: 74, rpm: 5200, gear: 4, throttlePct: 23, leanDeg: 12, waterC: 82, intakeC: 21)
        peaks.add(speedKmh: 187, rpm: 9800, leanDeg: -41)
        peaks.add(speedKmh: nil, rpm: nil, leanDeg: 44)
        onDash = DashArbiter.Output(turn: KawaProtocol.turnNames.firstIndex(of: "Left") ?? 1, distanceM: 300,
                                    source: "Nav")
    }

    // MARK: pairing

    func startScan() { link.startScan() }
    func stopScan() { link.stopScan() }

    func choose(_ bike: FoundBike) {
        link.choose(bike)
        bikeName = link.bikeName
    }

    func forget() {
        link.forget()
        bikeName = nil
        // the next bike does not start with this one's values
        snapshot = BikeSnapshot()
        peaks = LivePeaks()
        if !BikeSession.demo { UserDefaults.standard.removeObject(forKey: BikeSession.snapshotKey) }
    }

    /// Connected with the ignition on: the meter streams riding data then. A bike that sends none counts
    /// by its link.
    var talking: Bool {
        link.isReady && (telemetryAt.map { -$0.timeIntervalSinceNow < 10 } ?? true)
    }

    func resetPeaks() { peaks = LivePeaks() }

    // MARK: the log

    private static let logShown = 300
    static let version: String = {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] ?? "") (\(info?["CFBundleVersion"] ?? ""))"
    }()

    /// The whole log with what is needed to read it.
    func logText() -> String {
        let device = UIDevice.current
        return "KawaNav \(BikeSession.version), iOS \(device.systemVersion), bike \(snapshot.model ?? "unknown")\n\n" + logFile.text()
    }

    func clearLog() {
        logFile.clear()
        logLines = []
        add("Log cleared")
    }

    // MARK: the dash test

    /// Standing, or no speed known.
    var standing: Bool { (live.speedKmh ?? 0) < DashLab.standingKmh }

    private func labTick(_ now: Date) {
        if lab.walking {
            labStep += 1
            if labStep >= LabDash.walkSeconds {
                labStep = 0
                if lab.turn >= LabDash.lastTurn { lab.walking = false } else { lab.turn += 1 }
            }
        }
        if now.timeIntervalSince(iconsAt) >= BikeSession.iconsEvery {
            iconsAt = now
            link.write(iconsFrame(now), label: "test icons", urgent: true)
        }
        if lab.arrow { link.write(lab.arrowFrame, label: "test arrow", urgent: true) }
        if let raw = lab.repeated { link.write(raw, label: "test bytes", urgent: true) }
    }

    private func labChanged(_ old: LabDash) {
        if lab.on != old.on {
            add(lab.on ? "TEST started" : "TEST ended")
            labHeard.removeAll()
            labSent = nil
            labAnswer = nil
            iconsAt = .distantPast
            cleared = false
            if !lab.on {
                // the dash gets back what it had: no notices, no test name
                for c in old.notices.sorted() { labSend(DashLab.noticeFrame(category: c, on: false), "notice \(c) off") }
                if old.named { labSend(KawaProtocol.phoneNameFrame(UIDevice.current.model), "phone name back") }
                return
            }
        }
        guard lab.on else { return }
        for c in lab.notices.symmetricDifference(old.notices).sorted() {
            let on = lab.notices.contains(c)
            labSend(DashLab.noticeFrame(category: c, on: on), "notice \(c) \(on ? "on" : "off")")
        }
        if lab.battery != old.battery || lab.voice != old.voice || lab.headset != old.headset || lab.recording != old.recording {
            iconsAt = Date()
            labSend(iconsFrame(Date()), "icons battery \(lab.battery.map(String.init) ?? "real") voice \(lab.voice) headset \(lab.headset.map(String.init) ?? "real") recording \(lab.recording)")
        }
        if lab.arrow, !old.arrow || lab.arrowFrame != old.arrowFrame {
            if lab.walking != old.walking { labStep = 0 }
            labSend(lab.arrowFrame, "arrow \(lab.turn) \(lab.turnName) distance \(lab.shownDistance)" + (lab.text.map { " text \"\($0)\"" } ?? ""))
        } else if old.arrow, !lab.arrow {
            labSend(KawaProtocol.clearFrame(), "arrow off")
        }
    }

    /// Sends one frame of the dash test and writes it down with the dash's answer.
    func labSend(_ frame: [UInt8], _ what: String) {
        labType = Int(frame.first ?? 0)
        labSent = what
        labAnswer = nil
        // a newer urgent frame takes the place of a waiting one of its type: not for notices, sent several at once
        let sent = link.write(frame, label: "test", urgent: labType == 0x13 || labType == 0x14)
        add("TEST \(what)\(sent ? "" : " (not connected, not sent)"): \(KawaProtocol.hex(frame))")
    }

    /// What the rider sees on the dash, next to what was sent last.
    func labNote(_ note: String) { add("TEST SEEN after [\(labSent ?? "nothing")]: \(note)") }

    private func labReceived(_ frame: [UInt8]) {
        guard DashLab.mayLog(frame), let type = frame.first.map(Int.init) else { return }
        if let answer = DashLab.answer(frame), answer.type == labType, labAnswer == nil {
            labAnswer = answer.result == 0 ? "0" : String(answer.result)
            add("TEST answer to \(String(format: "%02X", answer.type)): \(answer.result)")
        }
        if DashLab.isStream(type), !lab.everything { return }
        let key = type == BikeFrames.ack ? 0x100 + (DashLab.answer(frame)?.type ?? 0) : type
        if !lab.everything, labHeard[key] == frame { return }
        labHeard[key] = frame
        add("RX \(KawaProtocol.hex(frame))")
    }

    // MARK: the dash, once a second

    /// Sends what the dash should show this second, and the status icons when they are due.
    func tick(_ output: DashArbiter.Output?) {
        guard !BikeSession.demo, link.isReady else { return }
        let now = Date()
        if lab.on, !standing { lab = LabDash() } // riding: the dash belongs to the navigation again
        if lab.on { return labTick(now) }
        if now.timeIntervalSince(iconsAt) >= BikeSession.iconsEvery,
           BikeFrames.GeneralCaps.allowed(decoder.caps, supported: { $0.statusIcons }) {
            iconsAt = now
            link.write(iconsFrame(now), label: "status icons", urgent: true)
        }
        if now.timeIntervalSince(infoAt) >= BikeSession.infoEvery, !requests.unsupported(BikeFrames.vehicleInfo) {
            infoAt = now
            requests.submitIfIdle(.init(frame: KawaProtocol.readRequest(BikeFrames.vehicleInfo),
                                        label: "vehicle info request", expect: .dataOrAck, priority: .poll))
        }
        guard BikeFrames.GeneralCaps.allowed(decoder.caps, supported: { $0.turnByTurn }) else { return }
        if let output {
            link.write(output.frame, label: output.description, urgent: true)
            cleared = false
        } else if !cleared {
            link.write(KawaProtocol.clearFrame(), label: "clear", urgent: true)
            cleared = true
        }
        if onDash != output { onDash = output }
    }

    private func iconsFrame(_ now: Date) -> [UInt8] {
        let device = UIDevice.current
        battery.accept(Int((device.batteryLevel * 100).rounded()), now: now.timeIntervalSince(started))
        let charging = device.batteryState == .charging || device.batteryState == .full
        let level = battery.percent.map { KawaProtocol.batteryLevel(percent: Double($0), charging: charging) }
            ?? KawaProtocol.batteryNone
        let headset = BikeSession.headsetConnected() ? 1 : 0
        if lab.on {
            return KawaProtocol.meterIndicationFrame(battery: lab.battery ?? level, voice: lab.voice,
                                                     headset: lab.headset ?? headset, ridingLog: lab.recording)
        }
        return KawaProtocol.meterIndicationFrame(battery: level, headset: headset)
    }

    /// A helmet intercom or headset is the audio output.
    private static func headsetConnected() -> Bool {
        let kinds: [AVAudioSession.Port] = [.bluetoothA2DP, .bluetoothHFP, .bluetoothLE]
        return AVAudioSession.sharedInstance().currentRoute.outputs.contains { kinds.contains($0.portType) }
    }

    private func save() {
        if BikeSession.demo { return }
        if let data = try? JSONEncoder().encode(snapshot) {
            UserDefaults.standard.set(data, forKey: BikeSession.snapshotKey)
        }
    }

    private func add(_ line: String) {
        logLines.append(logFile.add(line))
        if logLines.count > BikeSession.logShown { logLines.removeFirst(logLines.count - BikeSession.logShown) }
    }
}

extension BikeSession: BikeLinkDelegate {

    func link(_ link: BikeLink, changed state: BikeLink.State) {
        if BikeSession.demo { return }
        self.state = state
        requests.clear()
        telemetryAt = nil
        if state == .ready {
            decoder = BikeFrames.Decoder()
            noTurnByTurn = false
            cleared = false // whatever the dash still shows from before goes away with the first tick
            iconsAt = .distantPast
            infoAt = Date()
            // a moment for the meter to settle, as on Android
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, self.link.isReady else { return }
                KawaProtocol.startup().forEach { self.requests.submit($0) }
            }
        } else {
            live = BikeLive()
            onDash = nil
            lab = LabDash()
        }
    }

    func link(_ link: BikeLink, found bikes: [FoundBike]) {
        found = bikes
    }

    func link(_ link: BikeLink, log line: String) {
        add(line)
    }

    func link(_ link: BikeLink, received frame: [UInt8]) {
        requests.onFrame(frame)
        if lab.on { labReceived(frame) }
        guard let decoded = decoder.decode(frame) else { return }
        switch decoded {
        case .modelInfo(let m):
            // the VIN stays in the frame: only the model part is kept, and nothing of it is logged
            if snapshot.model != m.model {
                snapshot.model = m.model
                save()
            }
        case .generalCaps(let caps):
            noTurnByTurn = caps.valid && !caps.turnByTurn
        case .vehicleInfo(let i):
            var s = snapshot
            s.odometerKm = i.odometerKm ?? s.odometerKm
            s.rangeKm = i.rangeKm
            s.fuelBars = i.fuelBars
            s.batteryV = i.meterBatteryV ?? i.ecuBatteryV
            s.avgMileageKmL = i.avgMileageKmL
            s.tripAKm = i.tripAKm
            s.tripBKm = i.tripBKm
            s.totalTimeMin = i.totalTimeMin ?? s.totalTimeMin
            s.lowFuel = i.lowFuel
            s.readAt = Date()
            snapshot = s
            save()
        case .logExt(let e):
            if live.waterC != e.waterC { live.waterC = e.waterC }
            if live.intakeC != e.intakeC { live.intakeC = e.intakeC }
        case .telemetry(let t):
            telemetryAt = Date()
            var l = live
            l.speedKmh = t.speedKmh
            l.rpm = t.rpm
            l.gear = t.gear
            l.throttlePct = t.throttlePct
            l.leanDeg = t.leanDeg
            l.cruiseReady = t.cruiseReady
            l.cruiseWorking = t.cruiseWorking
            if lab.on, l.cruiseReady != live.cruiseReady || l.cruiseWorking != live.cruiseWorking {
                add("TEST cruise control: \(l.cruiseReady.map { $0 ? "on" : "off" } ?? "unknown")\(l.cruiseWorking == true ? ", holding the speed" : "")")
            }
            if l != live { live = l }
            var p = peaks
            p.add(speedKmh: t.speedKmh, rpm: t.rpm, leanDeg: t.leanDeg)
            if p != peaks { peaks = p }
        case .ack, .infoConfig, .other:
            break
        }
    }
}

extension BikeSession: BikeRequestsIo {

    func send(_ frame: [UInt8], label: String) -> Bool {
        link.write(frame, label: label)
    }

    func now() -> TimeInterval {
        Date().timeIntervalSince(started)
    }

    func schedule(after delay: TimeInterval, _ work: @escaping () -> Void) -> () -> Void {
        let item = DispatchWorkItem(block: work)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        return { item.cancel() }
    }

    func log(_ line: String) {
        add(line)
    }
}
