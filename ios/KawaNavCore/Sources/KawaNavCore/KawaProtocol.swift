import Foundation

/// Kawasaki BLE5 meter protocol, as used by Rideology The App Motorcycle. A port of the Android app's
/// `KawaProtocol.java`; docs/PROTOCOL.md says where each value comes from.
public enum KawaProtocol {
    public static let service = "92FAEC07-C075-4B7C-A6C2-BBD1D1A150F5"
    public static let writeCharacteristic = "ACF1B15C-10F9-4942-A32D-F9E019B95402"
    public static let notifyCharacteristics = [
        "3AABBB34-EAC0-40F5-9D50-3A1EE6787136",
        "02FAD1BD-358E-441C-B296-FE874AF38A7E",
        "5E119EBA-35A7-4463-A7AF-7FA40A302350",
    ]
    /// The services a Kawasaki dash advertises (Rideology's scan filter).
    public static let advertisedServices = [
        "C5664E44-D60B-4342-8B7B-35BD6AE28E3F",
        "4FBB7609-F50A-40C6-89A9-9BE7EA880E95",
        "99EB13AC-42C9-4745-8B76-C30141401CE5",
    ]
    /// The services of the meters before BLE5: another protocol, without turn-by-turn.
    public static let olderServices = [
        "5D0994F1-26C6-4AF0-9B30-A691D0F19EE1",
        "8C541DD9-7FAA-4045-A1B9-749E25DD7114",
    ]

    /// The meter has no BLE5 service but one of the older ones: a dash KawaNav cannot talk to.
    public static func olderDash(services: [String]) -> Bool {
        let list = services.map { $0.uppercased() }
        if list.contains(service) { return false }
        return olderServices.contains { list.contains($0) }
    }

    // MARK: navigation frame

    /// Navigation status (Ble5Value.n).
    public enum Flag: Int {
        case navigating = 0, rerouting = 1, arrived = 2, noNavigation = 3
    }

    /// Distance unit (Ble5Value.p).
    public enum Unit: Int {
        case km = 0, m = 1, mile = 2, ft = 3, yd = 4, none = 15
    }

    public static let turnNone = 0xFF
    public static let turnDeparture = 42
    public static let turnDestination = 43
    public static let maxDistance = 0xFFFFFF

    /// Turn type (Ble5Value.o), index == id on the wire.
    public static let turnNames: [String] = [
        "Straight", "Left", "Right", "Sharp left", "Sharp right",
        "Slight left", "Slight right", "U-turn left", "U-turn right",
        "Fork left", "Fork right", "Fork middle",
        "Ramp on left", "Ramp on right", "Exit left", "Exit right",
        "Merge left", "Merge right",
    ] + (1...12).map { "Rbt CW exit \($0)" } + (1...12).map { "Rbt CCW exit \($0)" }
      + ["Departure", "Destination"] + (1...12).map { "Waypoint \($0)" }

    /// The side a turn id (1 to 17) goes to: odd ids left up to the fork, even ones after 11, its middle (12 ramp left).
    public static func turnGoesLeft(_ id: Int) -> Bool { (id % 2 == 1) == (id < 11) }

    /// Turn-by-turn "NaviControlPoint" frame, 35 bytes.
    public static func naviFrame(flag: Int, turn: Int, unit: Int, distance: Int) -> [UInt8] {
        let d = max(0, min(maxDistance, distance))
        var b = [UInt8](repeating: 0xFF, count: 35)
        b[0] = 20
        b[1] = 8
        b[2] = 0
        b[5] = 5
        b[6] = 0x70
        b[7] = UInt8((flag & 0x0F) << 4)
        b[13] = UInt8((unit & 0x0F) << 4)
        b[15] = 5
        b[16] = 0x71
        b[17] = UInt8(turn & 0xFF)
        b[18] = UInt8((d >> 16) & 0xFF)
        b[19] = UInt8((d >> 8) & 0xFF)
        b[20] = UInt8(d & 0xFF)
        return b
    }

    /// A turn with its distance in metres, as the dash shows it while navigating.
    public static func naviFrame(turn: Int, metres: Int) -> [UInt8] {
        naviFrame(flag: Flag.navigating.rawValue, turn: turn, unit: Unit.m.rawValue, distance: metres)
    }

    /// Frame that tells the meter navigation has ended.
    public static func clearFrame() -> [UInt8] {
        naviFrame(flag: Flag.noNavigation.rawValue, turn: turnNone, unit: Unit.none.rawValue, distance: 0)
    }

    // MARK: status icons

    public static let batteryNone = 15

    /// Battery percentage to Ble5Value.j, same thresholds as Rideology.
    public static func batteryLevel(percent: Double) -> Int {
        if percent <= 0 { return batteryNone }
        if percent <= 10 { return 0 }
        if percent <= 30 { return 1 }
        if percent <= 70 { return 2 }
        return 3
    }

    /// Like `batteryLevel(percent:)`, charging: 7...10 (charging with 0...3 bars).
    public static func batteryLevel(percent: Double, charging: Bool) -> Int {
        let level = batteryLevel(percent: percent)
        return charging && level != batteryNone ? 7 + level : level
    }

    /// Status icon frame, 15 bytes. battery: 0 low...3 full, 15 n/a; voice: 0 idle; headset: 0 off,
    /// 1 on; ridingLog: 0 off, 1 recording, 2 paused.
    public static func meterIndicationFrame(battery: Int, voice: Int = 0, headset: Int, ridingLog: Int = 0) -> [UInt8] {
        var b = [UInt8](repeating: 0xFF, count: 15)
        b[0] = 19
        b[1] = 12
        b[2] = 0
        b[5] = 5
        b[6] = 0
        b[7] = UInt8(((battery & 0x0F) << 4) | (voice & 0x0F))
        b[8] = UInt8(((headset & 0x0F) << 4) | (ridingLog & 0x0F))
        return b
    }

    // MARK: requests

    public static let phoneNameBytes = 24

    /// Phone name frame, 35 bytes: the UTF-8 name in up to three 8-byte parts, cut at a character so
    /// it fits 24 bytes, zero-filled.
    public static func phoneNameFrame(_ name: String) -> [UInt8] {
        let text = phoneName(name)
        var b = [UInt8](repeating: 0, count: 35)
        b[0] = 11
        b[1] = 32
        b[2] = 0
        b[3] = 0xFF
        b[4] = 0xFF
        var part = 0
        while part < 3 && part * 8 < text.count {
            b[5 + part * 10] = 5
            b[6 + part * 10] = UInt8(part + 1)
            let n = min(8, text.count - part * 8)
            for i in 0..<n { b[7 + part * 10 + i] = text[part * 8 + i] }
            part += 1
        }
        return b
    }

    /// The name as UTF-8, without the characters beyond `phoneNameBytes`.
    public static func phoneName(_ name: String) -> [UInt8] {
        var s = name
        while s.utf8.count > phoneNameBytes { s.removeLast() }
        return Array(s.utf8)
    }

    /// Payload-less read request `<id> 00 00`.
    public static func readRequest(_ id: Int) -> [UInt8] {
        [UInt8(id & 0xFF), 0, 0]
    }

    private static func request(_ id: Int, length: Int, counter: Int) -> [UInt8] {
        var b = [UInt8](repeating: 0xFF, count: length)
        b[0] = UInt8(id & 0xFF)
        b[1] = UInt8(length - 3)
        b[2] = UInt8(counter & 0xFF)
        return b
    }

    private static func readBlock(_ b: inout [UInt8], _ offset: Int, _ block: Int) {
        b[offset] = 5
        b[offset + 1] = UInt8(block)
        b[offset + 2] = 0
    }

    /// 0x1B: reads the general settings (meter clock, shift lamp), block 0x0A. 15 bytes.
    public static func generalSettingsRead() -> [UInt8] {
        var b = request(BikeFrames.generalSettings, length: 15, counter: 0)
        readBlock(&b, 5, 0x0A)
        return b
    }

    /// 0x48: reads the vehicle settings (riding mode, power, KTRC, KQS…), block 0x09. 45 bytes.
    public static func vehicleSettingsRead() -> [UInt8] {
        var b = request(BikeFrames.vehicleSettings, length: 45, counter: 0)
        readBlock(&b, 5, 0x09)
        return b
    }

    /// 0x1E: reads the three maintenance reminders, blocks 0x0C, 0x0D, 0x0E. 45 bytes.
    public static func serviceIndicatorRead() -> [UInt8] {
        var b = request(BikeFrames.serviceIndicator, length: 45, counter: 1)
        readBlock(&b, 5, 0x0C)
        readBlock(&b, 15, 0x0D)
        readBlock(&b, 25, 0x0E)
        return b
    }

    /// The requests sent after connecting, in Rideology's order and read-only, as in the Android
    /// app's release builds: 03, 40, 1A, 1D, 47, 41, 1B, 48, 1E, 45 (no 0x08 init, no phone name,
    /// no clock).
    public static func startup(done: BikeRequests.Done? = nil) -> [BikeRequests.Request] {
        func ask(_ frame: [UInt8], _ label: String, _ expect: BikeRequests.Expect = .dataOrAck) -> BikeRequests.Request {
            BikeRequests.Request(frame: frame, label: label, expect: expect, priority: .startup, done: done)
        }
        return [
            ask(readRequest(BikeFrames.modelInfo), "model info request"),
            ask(readRequest(BikeFrames.infoConfig), "vehicle info config request"),
            ask(readRequest(BikeFrames.generalCaps), "capabilities request"),
            ask(readRequest(BikeFrames.serviceConfig), "maintenance config request"),
            ask(readRequest(BikeFrames.tuningConfig), "tuning config request"),
            ask(readRequest(BikeFrames.vehicleInfo), "vehicle info request"),
            ask(generalSettingsRead(), "general settings read"),
            ask(vehicleSettingsRead(), "vehicle settings read"),
            ask(serviceIndicatorRead(), "maintenance read"),
            ask(readRequest(BikeFrames.ridingLogExt), "riding log ext request", .ackOnly),
        ]
    }

    // MARK: hex

    public static func hex(_ data: [UInt8], separator: String = " ") -> String {
        data.map { byte in
            let s = String(byte, radix: 16, uppercase: true)
            return s.count == 1 ? "0" + s : s
        }.joined(separator: separator)
    }

    /// Parses "14 08 00 ff" / "140800ff" into bytes, or returns nil.
    public static func parseHex(_ s: String) -> [UInt8]? {
        let clean = Array(s.filter { $0.isHexDigit })
        if clean.isEmpty || clean.count % 2 != 0 { return nil }
        var out = [UInt8]()
        var i = 0
        while i < clean.count {
            guard let b = UInt8(String(clean[i...i + 1]), radix: 16) else { return nil }
            out.append(b)
            i += 2
        }
        return out
    }
}
