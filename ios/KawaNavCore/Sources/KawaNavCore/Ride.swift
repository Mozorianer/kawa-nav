import Foundation

/// One recorded second of a ride. What was not known then is nil.
public struct RideSample: Equatable {
    /// Seconds since 1970.
    public var time: Double
    public var latitude: Double?
    public var longitude: Double?
    public var accuracyM: Double?
    public var altitudeM: Double?
    public var gpsKmh: Double?
    /// The bike's own values.
    public var kmh: Double?
    public var rpm: Int?
    public var gear: Int?
    public var throttlePct: Double?
    public var leanDeg: Double?
    public var waterC: Double?

    public init(time: Double) { self.time = time }

    public var position: Coordinate? {
        guard let latitude, let longitude else { return nil }
        return Coordinate(latitude: latitude, longitude: longitude)
    }

    public var speed: Double? { kmh ?? gpsKmh }

    // MARK: the file, one line per second

    public static let header = "time;lat;lon;acc_m;alt_m;gps_kmh;kmh;rpm;gear;throttle_pct;lean_deg;water_c"

    public var line: String {
        func f(_ v: Double?, _ digits: Int) -> String {
            guard let v, v.isFinite else { return "" }
            return String(format: "%.\(digits)f", v)
        }
        return [f(time, 1), f(latitude, 6), f(longitude, 6), f(accuracyM, 0), f(altitudeM, 1), f(gpsKmh, 1), f(kmh, 1),
                rpm.map(String.init) ?? "", gear.map(String.init) ?? "", f(throttlePct, 0), f(leanDeg, 1), f(waterC, 0)]
            .joined(separator: ";")
    }

    /// Nil for the header and for a line cut off when the app was ended.
    public init?(line: String) {
        let c = line.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        guard c.count == 12, let time = Double(c[0]) else { return nil }
        self.time = time
        latitude = Double(c[1])
        longitude = Double(c[2])
        accuracyM = Double(c[3])
        altitudeM = Double(c[4])
        gpsKmh = Double(c[5])
        kmh = Double(c[6])
        rpm = Int(c[7])
        gear = Int(c[8])
        throttlePct = Double(c[9])
        leanDeg = Double(c[10])
        waterC = Double(c[11])
    }

    public static func parse(_ text: String) -> [RideSample] {
        text.split(separator: "\n").compactMap { RideSample(line: String($0)) }
    }
}

/// A ride in the list: what its seconds came to.
public struct RideSummary: Codable, Equatable, Identifiable {
    public var id: String
    public var start: Double
    public var end: Double
    /// Recorded seconds; a stop with the ignition off does not count.
    public var activeS = 0.0
    public var distanceM = 0.0
    public var maxKmh: Double?
    public var maxRpm: Int?
    public var maxLeanLeft: Double?
    public var maxLeanRight: Double?
    public var hasTrack = false
    /// False while it is being recorded.
    public var done = false
    public var byHand = false

    public init(id: String, start: Double, byHand: Bool = false) {
        self.id = id
        self.start = start
        self.end = start
        self.byHand = byHand
    }

    public var averageKmh: Double? {
        activeS >= 1 ? distanceM / activeS * 3.6 : nil
    }

    /// The bike rolled across the yard: a ride that started by itself and went nowhere is not kept.
    public var worthKeeping: Bool {
        activeS >= 1 && (byHand || distanceM >= 300)
    }
}

/// Adds up a ride second by second.
public struct RideMeter {
    public private(set) var summary: RideSummary
    private var peaks = LivePeaks()
    private var last: RideSample?

    /// A pause between two samples longer than this is a stop, not a slow second.
    static let gapS = 10.0
    static let accuracyM = 25.0

    public init(_ summary: RideSummary) {
        self.summary = summary
    }

    /// Continues a ride from its file.
    public init(_ summary: RideSummary, samples: [RideSample]) {
        var fresh = RideSummary(id: summary.id, start: summary.start, byHand: summary.byHand)
        fresh.done = summary.done
        self.init(fresh)
        samples.forEach { add($0) }
    }

    public mutating func add(_ s: RideSample) {
        if let last, s.time > last.time {
            let dt = s.time - last.time
            if dt <= RideMeter.gapS { summary.activeS += dt }
            // from fix to fix; where one is missing or poor, the speed over the time
            if let a = RideMeter.exact(last), let b = RideMeter.exact(s) {
                let d = Geo.distance(a, b)
                if d <= max(50, dt * 90) { summary.distanceM += d }
            } else if dt <= RideMeter.gapS, let v = s.speed {
                summary.distanceM += v / 3.6 * dt
            }
        }
        if s.position != nil { summary.hasTrack = true }
        peaks.add(speedKmh: s.speed, rpm: s.rpm, leanDeg: s.leanDeg)
        summary.maxKmh = peaks.speedKmh
        summary.maxRpm = peaks.rpm
        summary.maxLeanLeft = peaks.leanLeftDeg
        summary.maxLeanRight = peaks.leanRightDeg
        summary.end = max(summary.end, s.time)
        last = s
    }

    private static func exact(_ s: RideSample) -> Coordinate? {
        guard let p = s.position, (s.accuracyM ?? 0) <= accuracyM else { return nil }
        return p
    }
}

/// The track as GPX 1.1, for other apps.
public enum RideGpx {
    /// A route as a track, for other planners.
    public static func write(line: [Coordinate], name: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="KawaNav" xmlns="http://www.topografix.com/GPX/1/1">
        <trk><name>\(escape(name))</name><trkseg>

        """ + line.map { String(format: "<trkpt lat=\"%.6f\" lon=\"%.6f\"/>\n", $0.latitude, $0.longitude) }.joined()
            + "</trkseg></trk>\n</gpx>\n"
    }

    public static func write(_ samples: [RideSample], name: String) -> String {
        let iso = ISO8601DateFormatter()
        var out = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="KawaNav" xmlns="http://www.topografix.com/GPX/1/1">
        <trk><name>\(escape(name))</name><trkseg>

        """
        var last: Double?
        for s in samples {
            guard let p = s.position else { continue }
            if let last, s.time - last > 60 { out += "</trkseg><trkseg>\n" } // a stop
            last = s.time
            out += String(format: "<trkpt lat=\"%.6f\" lon=\"%.6f\">", p.latitude, p.longitude)
            if let alt = s.altitudeM { out += String(format: "<ele>%.1f</ele>", alt) }
            out += "<time>\(iso.string(from: Date(timeIntervalSince1970: s.time)))</time></trkpt>\n"
        }
        return out + "</trkseg></trk>\n</gpx>\n"
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
