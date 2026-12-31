import Foundation

/// Frames the BLE5 meter sends: vehicle data, riding log, answers. A port of the Android app's
/// `BikeFrames.java` for the frames the iOS app shows so far (0x03, 0x1A, 0x20, 0x40, 0x41, 0x45,
/// 0x4A); see docs/PROTOCOL.md for what is verified on which bike. A value the bike does not send is
/// `nil`.
public enum BikeFrames {
    public static let modelInfo = 0x03
    public static let meterInit = 0x08
    public static let meterIndication = 0x13
    public static let navigation = 0x14
    public static let generalCaps = 0x1A
    public static let generalSettings = 0x1B
    public static let serviceConfig = 0x1D
    public static let serviceIndicator = 0x1E
    public static let ack = 0x20
    public static let infoConfig = 0x40
    public static let vehicleInfo = 0x41
    public static let ridingLogExt = 0x45
    public static let tuningConfig = 0x47
    public static let vehicleSettings = 0x48
    public static let ridingLog = 0x4A
    public static let ridingLogHigh = 0x4B

    /// Short name of a frame type, for the log.
    public static func name(_ id: Int) -> String {
        switch id {
        case modelInfo: return "model info"
        case meterInit: return "meter indication init"
        case meterIndication: return "meter indication"
        case navigation: return "navigation"
        case generalCaps: return "general setting capability"
        case generalSettings: return "general settings"
        case serviceConfig: return "maintenance config"
        case serviceIndicator: return "maintenance"
        case ack: return "ack"
        case infoConfig: return "vehicle info config"
        case vehicleInfo: return "vehicle info"
        case ridingLogExt: return "riding log ext"
        case tuningConfig: return "tuning config"
        case vehicleSettings: return "vehicle settings"
        case ridingLog: return "riding log"
        case ridingLogHigh: return "riding log high"
        default: return "0x" + KawaProtocol.hex([UInt8(id & 0xFF)])
        }
    }

    /// A decoded frame. `other` is a type the iOS app does not decode yet.
    public enum Frame {
        case ack(Ack)
        case modelInfo(ModelInfo)
        case generalCaps(GeneralCaps)
        case infoConfig(InfoConfig)
        case vehicleInfo(VehicleInfo)
        case logExt(LogExt)
        case telemetry(Telemetry)
        case other(id: Int)
    }

    // MARK: answers

    /// 0x20: the meter took (or refused) a request. Byte 3 is the request's frame type, byte 4 the
    /// result (00 accepted, 01 rejected / not supported).
    public struct Ack {
        public let cmd: Int
        public let result: Int

        init(_ v: [UInt8]) {
            cmd = FrameReader.u8(v, 3)
            result = FrameReader.u8(v, 4)
        }

        public var accepted: Bool { result == 0 }

        /// True when `v` is the meter's ACK for a frame of type `type`, accepted or not.
        public static func confirms(_ v: [UInt8], type: Int) -> Bool {
            v.count > 3 && Int(v[0]) == BikeFrames.ack && Int(v[3]) == type
        }
    }

    /// 0x03: the VIN in ASCII chunks `02 71 <8>`, `02 72 <8>`, `02 73 <1…>`. Never log this frame.
    public struct ModelInfo {
        /// Model part (the first 8 characters of the VIN), nil if missing.
        public let model: String?
        /// Full VIN (13 or 17 characters), nil if not complete.
        public let vin: String?

        init(_ v: [UInt8]) {
            var parts: [String?] = [nil, nil, nil]
            var i = 5
            while i + 1 < v.count {
                let tag = Int(v[i + 1])
                if v[i] == 0x02 && tag >= 0x71 && tag <= 0x73 {
                    var text = ""
                    var k = i + 2
                    while k < i + 10 && k < v.count {
                        let c = v[k]
                        if c == 0xFF || c == 0 { break }
                        if c >= 0x20 && c < 0x7F { text.append(Character(UnicodeScalar(c))) }
                        k += 1
                    }
                    parts[tag - 0x71] = text.trimmingCharacters(in: .whitespaces)
                }
                i += 10
            }
            let first = parts[0] ?? ""
            model = first.isEmpty ? nil : first
            let all = first + (parts[1] ?? "") + (parts[2] ?? "")
            vin = model != nil && parts[1] != nil && (all.count == 17 || all.count == 13) ? all : nil
        }
    }

    // MARK: capabilities

    /// 0x1A: what the meter can show.
    public struct GeneralCaps {
        /// False while the meter is still preparing the frame: nothing is known about the dash then.
        public let valid: Bool
        /// Turn-by-turn supported unless the navi nibble is 15.
        public let turnByTurn: Bool
        /// Status icons supported unless every indicator field says "none".
        public let statusIcons: Bool

        init(_ v: [UInt8]) {
            valid = v.count < 15 || !BikeFrames.retryRequired(v, 5, 6, 14)
            turnByTurn = FrameReader.bits(v, 12, 0xF0) != 15
            let sub = [FrameReader.bits(v, 12, 0x0C), FrameReader.bits(v, 12, 0x03),
                       FrameReader.bits(v, 13, 0xC0), FrameReader.bits(v, 13, 0x30)]
            statusIcons = !(FrameReader.bits(v, 11, 0x0F) == 15 && sub.allSatisfy { $0 == 3 })
        }

        /// Whether a frame of this kind may go out at all: Rideology keeps sending when the
        /// capability frame has not arrived or is not ready, because then nothing is known.
        public static func allowed(_ caps: GeneralCaps?, supported: (GeneralCaps) -> Bool) -> Bool {
            guard let caps, caps.valid else { return true }
            return supported(caps)
        }
    }

    /// Rideology's "retry" check on config frames: a block is there but its flag byte says the data
    /// is not ready yet (bit 0 clear).
    static func retryRequired(_ v: [UInt8], _ a: Int, _ b: Int, _ flag: Int) -> Bool {
        (FrameReader.u8(v, a) != 0xFF || FrameReader.u8(v, b) != 0xFF) && (FrameReader.u8(v, flag) & 1) == 0
    }

    /// One 2-bit (or 4-bit) support flag of the 0x40 config frame.
    public struct Flag {
        let index: Int
        let mask: Int

        public static let totalDistance = Flag(index: 7, mask: 0xC0)
        public static let totalFuel = Flag(index: 7, mask: 0x30)
        public static let fuelRate = Flag(index: 7, mask: 0x0C)
        public static let ecuBattery = Flag(index: 7, mask: 0x03)
        public static let waterTemp = Flag(index: 8, mask: 0xC0)
        public static let oilTemp = Flag(index: 8, mask: 0x30)
        public static let intakeTemp = Flag(index: 8, mask: 0x0C)
        public static let fuelInjection = Flag(index: 9, mask: 0x30)
        public static let wheelSpeed = Flag(index: 9, mask: 0x0C)
        public static let engineSpeed = Flag(index: 9, mask: 0x03)
        public static let gear = Flag(index: 10, mask: 0xF0)
        public static let throttle = Flag(index: 10, mask: 0x0C)
        public static let acceleration = Flag(index: 10, mask: 0x03)
        public static let lean = Flag(index: 11, mask: 0xC0)
        public static let odometer = Flag(index: 27, mask: 0xC0)
        public static let fuelGauge = Flag(index: 27, mask: 0x30)
        public static let avgMileage = Flag(index: 27, mask: 0x0C)
        public static let meterBattery = Flag(index: 27, mask: 0x03)
        public static let tripA = Flag(index: 28, mask: 0xC0)
        public static let tripB = Flag(index: 28, mask: 0x30)
        public static let avgSpeed = Flag(index: 28, mask: 0x0C)
        public static let outsideTemp = Flag(index: 28, mask: 0x03)
        public static let range = Flag(index: 29, mask: 0x30)
        public static let fuelConsumption = Flag(index: 29, mask: 0x0C)
        public static let totalTime = Flag(index: 29, mask: 0x03)
        public static let instantFuel = Flag(index: 31, mask: 0x0C)
        public static let lowFuel = Flag(index: 31, mask: 0x03)
        public static let maxLeanLeft = Flag(index: 32, mask: 0xC0)
        public static let maxLeanRight = Flag(index: 32, mask: 0x30)
        public static let odometerValid = Flag(index: 33, mask: 0x80)
        public static let meterBatteryValid = Flag(index: 33, mask: 0x40)
        public static let avgMileageValid = Flag(index: 33, mask: 0x20)
        public static let instantFuelValid = Flag(index: 33, mask: 0x10)
        public static let tripAValid = Flag(index: 33, mask: 0x08)
        public static let tripBValid = Flag(index: 33, mask: 0x04)
        public static let avgSpeedValid = Flag(index: 33, mask: 0x02)
        public static let rangeValid = Flag(index: 34, mask: 0x40)
        public static let totalTimeValid = Flag(index: 34, mask: 0x20)
    }

    /// 0x40: which vehicle-info and riding-log values this bike has. 0 or 1: yes (and which of two
    /// scalings), 2 or 3: no.
    public struct InfoConfig {
        let raw: [UInt8]
        public let valid: Bool

        init(_ v: [UInt8]) {
            raw = v
            valid = v.count >= 35 && !(BikeFrames.retryRequired(v, 5, 6, 14)
                || BikeFrames.retryRequired(v, 15, 16, 24) || BikeFrames.retryRequired(v, 25, 26, 34))
        }

        /// The flag's value (0...3, 0...15 for the gear), −1 past the end.
        public func flag(_ f: Flag) -> Int {
            FrameReader.bits(raw, f.index, f.mask)
        }

        /// The bike has this value.
        public func supported(_ f: Flag) -> Bool {
            let x = flag(f)
            return x == 0 || x == 1
        }
    }

    /// True unless the config is known and says the bike does not have the value.
    static func has(_ c: InfoConfig?, _ f: Flag) -> Bool {
        c?.supported(f) ?? true
    }

    /// The 0x40 nibble is exactly 0; an unknown config counts as 0, as Rideology's default does.
    static func present0(_ c: InfoConfig?, _ f: Flag) -> Bool {
        c.map { $0.flag(f) == 0 } ?? true
    }

    /// The config is known and its flag is exactly 0.
    static func zero(_ c: InfoConfig?, _ f: Flag) -> Bool {
        c.map { $0.flag(f) == 0 } ?? false
    }

    /// A value's "valid" bit: when the config says the bike sends one, the bit must be 0 for the
    /// value to count.
    static func validBit(_ v: [UInt8], _ i: Int, _ bit: Int, _ c: InfoConfig?, _ f: Flag) -> Bool {
        if !zero(c, f) { return true }
        return FrameReader.inPresentBlock(v, i) && (Int(v[i]) & (1 << bit)) == 0
    }

    /// The 0x40 nibble of a value: 0/1 = present and selects the scaling; nil = absent or unknown.
    static func mode(_ c: InfoConfig?, _ f: Flag) -> Int? {
        guard let x = c?.flag(f), x == 0 || x == 1 else { return nil }
        return x
    }

    // MARK: vehicle data

    /// 0x41: snapshot of the meter, the answer to `41 00 00`. 85 bytes. Placeholders the meter fills
    /// in while it has no value, and values marked "not current", are `nil`.
    public struct VehicleInfo {
        public let ecuBatteryV: Double?
        public let meterBatteryV: Double?
        public let odometerKm: Int?
        /// Fuel gauge bars as on the dash: 1 to 6, or 0 on reserve.
        public let fuelBars: Int?
        /// Average mileage and fuel consumption in km/L, whatever unit the dash is set to.
        public let avgMileageKmL: Double?
        public let fuelConsumptionKmL: Double?
        public let tripAKm: Double?
        public let tripBKm: Double?
        public let avgSpeedKmh: Int?
        public let outsideC: Double?
        public let rangeKm: Int?
        /// Total running time in minutes.
        public let totalTimeMin: Int?
        public let maxLeanLeft: Int?
        public let maxLeanRight: Int?
        /// The dash's low fuel warning; nil when the bike has none.
        public let lowFuel: Bool?

        init(_ v: [UInt8], _ c: InfoConfig?) {
            let u8 = { (i: Int) in FrameReader.u8(v, i) }
            let be16 = { (i: Int) in FrameReader.be16(v, i) }
            let inBlock = { (i: Int) in FrameReader.inPresentBlock(v, i) }

            ecuBatteryV = inBlock(14) && has(c, .ecuBattery) && u8(14) != 0xFF ? Double(u8(14)) * 20.0 / 256.0 : nil

            let odo = inBlock(29) && present0(c, .odometer) ? (u8(27) & 0x0F) << 16 | be16(28) : -1
            odometerKm = odo >= 0 && odo != 0xFFFFF && validBit(v, 27, 6, c, .odometerValid) ? odo : nil

            let bars = inBlock(30) && has(c, .fuelGauge) ? u8(30) & 0x0F : -1
            fuelBars = bars >= 0 && bars != 0x0F ? bars : nil

            let mileage = inBlock(33) && present0(c, .avgMileage) ? (u8(32) & 0x03) << 8 | u8(33) : -1
            avgMileageKmL = mileage >= 0 && mileage != 0x3FF && validBit(v, 27, 4, c, .avgMileageValid)
                ? Double(mileage) * 0.1 : nil

            let meter = inBlock(34) && present0(c, .meterBattery) ? u8(34) : -1
            meterBatteryV = meter >= 0 && meter != 0xFF && validBit(v, 27, 5, c, .meterBatteryValid)
                ? Double(meter) * 0.1 : nil

            let tripA = inBlock(39) && has(c, .tripA) ? (u8(37) & 0x01) << 16 | be16(38) : -1
            tripAKm = tripA >= 0 && tripA != 0x1FFFF && validBit(v, 37, 7, c, .tripAValid) ? Double(tripA) * 0.1 : nil
            let tripB = inBlock(42) && has(c, .tripB) ? (u8(40) & 0x01) << 16 | be16(41) : -1
            tripBKm = tripB >= 0 && tripB != 0x1FFFF && validBit(v, 37, 6, c, .tripBValid) ? Double(tripB) * 0.1 : nil

            let avgSpeed = inBlock(43) && has(c, .avgSpeed) ? u8(43) : -1
            avgSpeedKmh = avgSpeed >= 0 && avgSpeed != 0xFF && validBit(v, 37, 5, c, .avgSpeedValid) ? avgSpeed : nil

            outsideC = inBlock(44) && has(c, .outsideTemp) && u8(44) != 0xFF ? Double(u8(44) - 60) : nil

            let range = inBlock(48) && has(c, .range) ? (u8(47) & 0x03) << 8 | u8(48) : -1
            rangeKm = range >= 0 && range != 0x3FF && validBit(v, 47, 7, c, .rangeValid) ? range : nil

            let consumption = inBlock(50) && has(c, .fuelConsumption) ? (u8(49) & 0x03) << 8 | u8(50) : -1
            fuelConsumptionKmL = consumption >= 0 && consumption != 0x3FF ? Double(consumption) * 0.1 : nil

            let time = inBlock(52) && has(c, .totalTime) ? (u8(51) & 0x1F) << 8 | u8(52) : -1
            totalTimeMin = time >= 0 && time != 0x1FFF && validBit(v, 47, 6, c, .totalTimeValid) ? time : nil

            // max lean: bytes 53/54 (7 bits, 127 = none), gated by 0x40 byte 32 and their bits in byte 47
            func lean(_ i: Int, _ validBitOf47: Int, _ f: Flag) -> Int? {
                if !inBlock(i) || !zero(c, f) || !inBlock(47) || (u8(47) & (1 << validBitOf47)) != 0 { return nil }
                let deg = u8(i) & 0x7F
                return deg == 127 ? nil : deg
            }
            maxLeanLeft = lean(53, 3, .maxLeanLeft)
            maxLeanRight = lean(54, 2, .maxLeanRight)

            // a warning, so only on the config's word: a Z900 sends 3 there and FF
            lowFuel = inBlock(31) && zero(c, .lowFuel) ? (u8(31) & 0x0F) == 0 : nil
        }
    }

    /// 0x45: riding log extension: temperatures, instant fuel, and in its long form the dash's own
    /// values again. The meter streams it once asked.
    public struct LogExt {
        public let waterC: Double?
        public let oilC: Double?
        public let intakeC: Double?
        /// Instant fuel consumption in km/L.
        public let instantFuelKmL: Double?
        /// The long form (longer than 58 bytes): the same numbers as the 0x41, every second.
        public let odometerKm: Int?
        public let fuelBars: Int?
        public let meterBatteryV: Double?

        init(_ v: [UInt8], _ c: InfoConfig?) {
            let u8 = { (i: Int) in FrameReader.u8(v, i) }
            let inBlock = { (i: Int) in FrameReader.inPresentBlock(v, i) }

            // a temperature only once the 0x40 is in, and never 00 (a sensor reading nothing) or FF
            func temp(_ i: Int, _ offset: Int, _ f: Flag) -> Double? {
                guard let c, inBlock(i), c.supported(f), u8(i) != 0xFF, u8(i) != 0 else { return nil }
                return Double(u8(i) - offset)
            }
            waterC = temp(17, 40, .waterTemp)
            oilC = temp(19, 60, .oilTemp)
            intakeC = temp(20, 40, .intakeTemp)

            // the tail's "this value is current" rule: gated on the frame length alone, as Rideology does
            func current(_ i: Int, _ bit: Int, _ f: Flag) -> Bool {
                if !zero(c, f) { return true }
                return v.count > i && (u8(i) & (1 << bit)) == 0
            }
            let fuel = inBlock(28) && present0(c, .instantFuel) && u8(27) != 0xFF && current(27, 4, .instantFuelValid)
                ? (u8(27) & 0x03) << 8 | u8(28) : -1
            instantFuelKmL = fuel >= 0 && fuel != 0x3FF ? Double(fuel) * 0.1 : nil

            let odo = v.count > 59 && present0(c, .odometer) ? (u8(57) & 0x0F) << 16 | FrameReader.be16(v, 58) : -1
            odometerKm = odo >= 0 && odo != 0xFFFFF && current(57, 6, .odometerValid) ? odo : nil
            let bars = v.count > 60 && has(c, .fuelGauge) ? u8(60) & 0x0F : -1
            fuelBars = bars >= 0 && bars != 0x0F ? bars : nil
            let meter = v.count > 64 && present0(c, .meterBattery) ? u8(64) : -1
            meterBatteryV = meter >= 0 && meter != 0xFF && current(57, 5, .meterBatteryValid) ? Double(meter) * 0.1 : nil
        }
    }

    /// 0x4A: live riding data, streamed by the meter without being asked for. Which of the two
    /// scalings per value applies is decided by that value's 0x40 nibble.
    public struct Telemetry {
        public let speedKmh: Double?
        public let rpm: Int?
        /// 0 neutral, 1...6.
        public let gear: Int?
        public let throttlePct: Double?
        public let accelG: Double?
        /// Degrees, + right / − left.
        public let leanDeg: Double?
        /// The cruise control is switched on; nil when the bike does not say.
        public let cruiseReady: Bool?
        /// It holds the speed.
        public let cruiseWorking: Bool?

        init(_ v: [UInt8], _ c: InfoConfig?) {
            let u8 = { (i: Int) in FrameReader.u8(v, i) }
            // a block whose header is FF is absent, and one the frame stops inside of counts as absent too
            func fullBlock(_ offset: Int) -> Bool {
                v.count >= offset + 9 && v[offset] != 0xFF && v[offset + 1] != 0xFF
            }
            let blk1 = fullBlock(5), blk2 = fullBlock(15)

            if blk1, let m = mode(c, .wheelSpeed) {
                speedKmh = m == 1 ? Double((u8(9) & 0x01) << 8 | u8(10)) : Double(FrameReader.be16(v, 9)) * 0.01220703125
            } else {
                speedKmh = nil
            }
            if blk1, let m = mode(c, .engineSpeed) {
                rpm = m == 1 ? FrameReader.be16(v, 11) / 4 : (u8(11) & 0x7F) << 8 | u8(12)
            } else {
                rpm = nil
            }
            // single bytes the meter leaves at FF when it has no value
            let gearByte = blk1 ? u8(13) : 0xFF
            gear = gearByte != 0xFF && (gearByte & 0x0F) != 0x0F && has(c, .gear) ? gearByte & 0x0F : nil
            // mode 1 counts the byte out of 255, mode 0 out of 128: past that it is "no value"
            if blk1, v.count > 14, let m = mode(c, .throttle) {
                throttlePct = m == 1 ? Double(u8(14)) * 0.3921568627 : (u8(14) <= 128 ? Double(u8(14)) * 0.78125 : nil)
            } else {
                throttlePct = nil
            }
            if blk2, let m = mode(c, .acceleration), u8(17) != 0xFF || u8(18) != 0xFF {
                accelG = Double((u8(17) & 0x01) << 8 | u8(18)) * 0.01 - (m == 1 ? 0 : 2.0)
            } else {
                accelG = nil
            }
            if blk2, let m = mode(c, .lean), u8(19) != 0xFF || u8(20) != 0xFF {
                leanDeg = m == 1 ? Double((u8(19) & 0x0F) << 8 | u8(20)) * 0.1
                    : Double((u8(19) & 0x07) << 8 | u8(20)) * 0.1953125 - 100.0
            } else {
                leanDeg = nil
            }
            let cruise = v.count > 87 && v[85] != 0xFF && v[86] != 0xFF ? u8(87) : 0xFF
            cruiseReady = cruise == 0xFF ? nil : cruise & 1 != 0
            cruiseWorking = cruise == 0xFF ? nil : cruise & 2 != 0
        }
    }

    // MARK: decoder

    /// Decodes the frames of one connection. Remembers the config frames (0x40, 0x1A), since they
    /// decide which values of the later frames are real.
    public struct Decoder {
        public private(set) var info: InfoConfig?
        public private(set) var caps: GeneralCaps?

        public init() {}

        /// The decoded frame; nil for an empty one and for a riding-log frame shorter than the length
        /// its header states (every byte it is missing would read as a value).
        public mutating func decode(_ v: [UInt8]) -> Frame? {
            guard let first = v.first else { return nil }
            let type = Int(first)
            if (type == ridingLog || type == ridingLogHigh) && v.count >= 2 && v.count < Int(v[1]) + 3 {
                return nil
            }
            switch type {
            case ack: return .ack(Ack(v))
            case modelInfo: return .modelInfo(ModelInfo(v))
            case generalCaps:
                let caps = GeneralCaps(v)
                self.caps = caps
                return .generalCaps(caps)
            case infoConfig:
                let info = InfoConfig(v)
                self.info = info
                return .infoConfig(info)
            case vehicleInfo: return .vehicleInfo(VehicleInfo(v, info))
            case ridingLogExt: return .logExt(LogExt(v, info))
            case ridingLog: return .telemetry(Telemetry(v, info))
            default: return .other(id: type)
            }
        }
    }
}
