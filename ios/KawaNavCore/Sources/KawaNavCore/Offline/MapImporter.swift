import Foundation

/// Turns an OpenStreetMap extract (PBF, as Geofabrik gives them) into the graph of a region, on the phone:
/// the roads, their junctions, bends, surface and speed limits, the hazards on them and the petrol
/// stations. The import of `PbfImporter.java`, without its rounds: it holds the road points of the
/// region in memory, some 25 bytes each, which is right for a state, not for a whole large country.
public final class MapImporter {

    public enum Step: Equatable { case roads, points, building, bends, map }

    public struct Cancelled: Error {}
    /// More road points than a phone can hold: a part of the region has to do.
    public struct TooLarge: Error {}

    static let maxPoints = 60_000_000

    let source: URL
    private let progress: (Step, Double) -> Void
    private let cancelled: () -> Bool

    /// `progress` gets 0...1 for each step; both are called from other threads.
    public init(_ source: URL, progress: @escaping (Step, Double) -> Void = { _, _ in }, cancelled: @escaping () -> Bool = { false }) {
        self.source = source
        self.progress = progress
        self.cancelled = cancelled
    }

    /// Writes the graph to `target`; what is there already is replaced only when all went well.
    /// The number of roads (edges).
    @discardableResult
    public func run(to target: URL) throws -> Int {
        let file = try PbfFile(source)
        let all = 0..<file.blocks.count
        let withWays = file.sorted ? try file.blocks(of: 1) : all, withNodes = file.sorted ? try file.blocks(of: 0) : all

        // the ways: their tags, and the numbers of their points
        var roads: [Road] = [], refs: [Int64] = [], names = Names(), stations: [Station] = []
        try each(withWays, .roads) { i -> WayChunk? in
            try file.block(i) { WayChunk($0) }
        } merge: { chunk in
            let numbers = chunk.names.map { names.number($0) }
            for r in chunk.roads {
                var road = r
                road.from += refs.count
                road.name = numbers[r.name]
                roads.append(road)
            }
            stations += chunk.stations
            refs += chunk.refs
            if refs.count > MapImporter.maxPoints { throw TooLarge() }
        }

        // each node once, by id
        let needed = (refs + stations.map(\.node)).sorted()
        var ids: [Int64] = [], shared: [Bool] = []
        ids.reserveCapacity(needed.count)
        shared.reserveCapacity(needed.count)
        for id in needed {
            if ids.last == id { shared[shared.count - 1] = true } else {
                ids.append(id)
                shared.append(false)
            }
        }
        try check()

        // where they are, and the places on the roads
        var lat = [Int32](repeating: .min, count: ids.count), lon = lat
        var places: [Place] = []
        try lat.withUnsafeMutableBufferPointer { la in
            try lon.withUnsafeMutableBufferPointer { lo in
                let (la, lo) = (Pointer(la.baseAddress), Pointer(lo.baseAddress))
                try ids.withUnsafeBufferPointer { ids in
                    let wanted = ids
                    try each(withNodes, .points) { i -> [Place]? in
                        // each id is at its own index: the threads never write the same place
                        try file.block(i) { MapImporter.nodes($0, wanted, la.p, lo.p) }
                    } merge: { places += $0 }
                }
            }
        }
        for s in stations {
            let i = MapImporter.index(ids, s.node)
            if i >= 0, lat[i] != .min { places.append(Place(kind: Hazard.fuel, lat: lat[i], lon: lon[i], name: s.name)) }
        }

        progress(.building, 0)
        let builder = RouteGraphBuilder(ids: ids, shared: shared, lat: lat, lon: lon)
        for (i, r) in roads.enumerated() {
            if i % 20_000 == 0 {
                try check()
                progress(.building, 0.7 * Double(i) / Double(max(1, roads.count)))
            }
            builder.add(r, refs[r.from..<(r.from + r.count)])
        }
        roads = []
        refs = []
        let edges = try builder.write(to: target, names: &names, places: places) { step, part in
            try self.check()
            self.progress(step, part)
        }
        return edges
    }

    func check() throws { if cancelled() { throw Cancelled() } }

    /// Reads blocks in several threads and hands the results on in the order of the file. A nil ends it.
    func each<T>(_ range: Range<Int>, _ step: Step, read: @escaping (Int) throws -> T?, merge: (T) throws -> Void) throws {
        let batch = max(4, min(16, 4 * ProcessInfo.processInfo.activeProcessorCount))
        var at = range.lowerBound
        while at < range.upperBound {
            try check()
            progress(step, Double(at - range.lowerBound) / Double(range.count))
            let n = min(batch, range.upperBound - at), from = at
            var results = [Result<T?, Error>](repeating: .success(nil), count: n)
            results.withUnsafeMutableBufferPointer { out in
                let out = Pointer(out.baseAddress)
                DispatchQueue.concurrentPerform(iterations: n) { i in out.p![i] = Result { try read(from + i) } }
            }
            for r in results {
                guard let t = try r.get() else { return }
                try merge(t)
            }
            at += n
        }
        progress(step, 1)
    }

    func tell(_ step: Step, _ part: Double) { progress(step, part) }

    /// Lets the threads share a buffer whose places they keep apart themselves.
    struct Pointer<T>: @unchecked Sendable {
        let p: UnsafeMutablePointer<T>?
        init(_ p: UnsafeMutablePointer<T>?) { self.p = p }
    }

    /// The place of `id` in a sorted list, −1 when it is not there.
    static func index(_ ids: [Int64], _ id: Int64) -> Int { ids.withUnsafeBufferPointer { index($0, id, from: 0) } }

    static func index(_ ids: UnsafeBufferPointer<Int64>, _ id: Int64, from: Int) -> Int {
        var lo = from, hi = ids.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2, v = ids[mid]
            if v == id { return mid }
            if v < id { lo = mid + 1 } else { hi = mid - 1 }
        }
        return -1 - lo
    }

    // MARK: ways

    struct Road {
        var from: Int
        let count: Int
        let flags: RouteGraph.Flags
        var name: Int
    }

    /// A petrol station drawn as an area: one of its corners says where it is.
    struct Station {
        let node: Int64
        let name: String
    }

    struct Place {
        let kind: Int
        let lat, lon: Int32
        var name = ""
    }

    /// Texts, each once.
    struct Names {
        private(set) var list = ["\t"]
        private var numbers = ["\t": 0]

        mutating func number(_ s: String) -> Int {
            if let n = numbers[s] { return n }
            numbers[s] = list.count
            list.append(s)
            return list.count - 1
        }
    }

    /// The roads of one block.
    private struct WayChunk {
        var roads: [Road] = [], refs: [Int64] = [], stations: [Station] = []
        private var texts = Names()
        var names: [String] { texts.list }

        init(_ block: PbfBlock) {
            guard block.has([.highway, .amenity]) else { return }
            var tags = OsmTags()
            for g in block.groups {
                var p = g
                while p.more {
                    let k = p.int()
                    guard k >> 3 == 3 else { p.skip(k); continue }
                    way(p.part(), block, &tags)
                }
            }
        }

        private mutating func way(_ way: Pb, _ block: PbfBlock, _ tags: inout OsmTags) {
            var p = way, keys: Pb?, values: Pb?, points: Pb?
            while p.more {
                let k = p.int()
                switch k {
                case 2 << 3 | 2: keys = p.part()
                case 3 << 3 | 2: values = p.part()
                case 8 << 3 | 2: points = p.part()
                default: p.skip(k)
                }
            }
            guard var keys, var values, var points else { return }
            tags.clear()
            while keys.more && values.more { tags.set(block, keys.int(), values.int()) }
            if tags.has(.amenity), tags.text(.amenity, block) == "fuel" {
                stations.append(Station(node: points.sint(), name: MapImporter.stationName(tags, block)))
                return
            }
            guard tags.has(.highway) else { return }
            let highway = tags.text(.highway, block)
            guard let cls = WayRules.classes[highway] else { return }
            let from = refs.count
            var id: Int64 = 0
            while points.more {
                id &+= points.sint()
                refs.append(id)
            }
            guard refs.count - from >= 2 else {
                refs.removeLast(refs.count - from)
                return
            }
            let clean = { (s: String) in s.replacingOccurrences(of: "\t", with: " ") }
            roads.append(Road(from: from, count: refs.count - from, flags: WayRules.flags(cls, highway) { tags.text($0, block) },
                              name: texts.number(clean(tags.text(.name, block)) + "\t" + clean(tags.text(.ref, block)))))
        }
    }

    static func stationName(_ tags: OsmTags, _ block: PbfBlock) -> String {
        let brand = tags.text(.brand, block)
        return (brand.isEmpty ? tags.text(.name, block) : brand).replacingOccurrences(of: "\t", with: " ")
    }

    // MARK: nodes

    /// Puts the coordinates of the block's nodes where they are wanted; the hazards and stations among them.
    private static func nodes(_ block: PbfBlock, _ wanted: UnsafeBufferPointer<Int64>,
                              _ lat: UnsafeMutablePointer<Int32>?, _ lon: UnsafeMutablePointer<Int32>?) -> [Place] {
        var places: [Place] = []
        let tagged = block.has([.hazard, .railway, .ford, .trafficCalming, .barrier, .trafficSign, .amenity])
        eachNode(block, tagged: tagged, wanted, lat, lon) { tags, la, lo in
            if let kind = Hazard.kind(onNode: { tags.text($0, block) }) {
                places.append(Place(kind: kind, lat: la, lon: lo, name: kind == Hazard.fuel ? stationName(tags, block) : ""))
            }
        }
        return places
    }

    /// Puts the coordinates of the block's nodes where they are wanted and, if `tagged`, hands out those with known tags.
    static func eachNode(_ block: PbfBlock, tagged: Bool, _ wanted: UnsafeBufferPointer<Int64>, _ lat: UnsafeMutablePointer<Int32>?,
                         _ lon: UnsafeMutablePointer<Int32>?, _ use: (OsmTags, Int32, Int32) -> Void) {
        var hint = 0, tags = OsmTags()

        func take(_ id: Int64, _ la: Int32, _ lo: Int32) {
            // nodes come sorted: on from where the last one was
            var i = hint
            if !(hint < wanted.count && wanted[hint] == id) {
                let ahead = hint < wanted.count && id > wanted[hint]
                i = index(wanted, id, from: ahead ? hint : 0)
            }
            if i >= 0 {
                lat![i] = la
                lon![i] = lo
                hint = i + 1
            } else {
                hint = -1 - i
            }
            if tags.any { use(tags, la, lo) }
        }

        for g in block.groups {
            var p = g
            while p.more {
                let k = p.int()
                if k == 2 << 3 | 2 {
                    var d = p.part(), ids: Pb?, las: Pb?, los: Pb?, kv: Pb?
                    while d.more {
                        let k = d.int()
                        switch k {
                        case 1 << 3 | 2: ids = d.part()
                        case 8 << 3 | 2: las = d.part()
                        case 9 << 3 | 2: los = d.part()
                        case 10 << 3 | 2: kv = d.part()
                        default: d.skip(k)
                        }
                    }
                    guard var ids, var las, var los else { continue }
                    var id: Int64 = 0, la: Int64 = 0, lo: Int64 = 0
                    while ids.more {
                        id &+= ids.sint()
                        la &+= las.sint()
                        lo &+= los.sint()
                        if tagged {
                            tags.clear()
                            while kv?.more == true, let key = kv?.int(), key != 0 { tags.set(block, key, kv?.int() ?? 0) }
                        }
                        take(id, block.lat7(la), block.lon7(lo))
                    }
                } else if k == 1 << 3 | 2 {
                    var n = p.part(), id: Int64 = 0, la: Int64 = 0, lo: Int64 = 0, keys: Pb?, values: Pb?
                    while n.more {
                        let k = n.int()
                        switch k {
                        case 1 << 3: id = n.sint()
                        case 8 << 3: la = n.sint()
                        case 9 << 3: lo = n.sint()
                        case 2 << 3 | 2: keys = n.part()
                        case 3 << 3 | 2: values = n.part()
                        default: n.skip(k)
                        }
                    }
                    tags.clear()
                    while tagged, keys?.more == true, let key = keys?.int(), let value = values?.int() { tags.set(block, key, value) }
                    take(id, block.lat7(la), block.lon7(lo))
                } else {
                    p.skip(k)
                }
            }
        }
    }
}

/// What the tags of a way say about riding it (`RouteGraphBuilder.attributes` of the Android app).
enum WayRules {
    static let classes = Dictionary(uniqueKeysWithValues: RouteGraph.classes.enumerated().map { ($1, $0) })

    static func flags(_ cls: Int, _ highway: String, _ tag: (OsmKey) -> String) -> RouteGraph.Flags {
        let junction = tag(.junction), surface = tag(.surface)
        let ring = junction == "roundabout" || junction == "circular"
        var f = Int32(cls)
        f |= Int32(oneway(tag(.oneway), motorway: highway == "motorway", ring: ring)) << RouteGraph.Flags.onewayShift
        if ring { f |= RouteGraph.Flags.roundabout }
        f |= Int32(level(surface, tag(.tracktype), tag(.smoothness))) << RouteGraph.Flags.surfaceShift
        if ["cobblestone", "sett", "unhewn_cobblestone", "cobblestone:flattened", "metal", "wood"].contains(surface) { f |= RouteGraph.Flags.cobbles }
        if tag(.toll) == "yes" { f |= RouteGraph.Flags.toll }

        let limit = tag(.maxspeed).lowercased()
        var kmh = 0, urban = false
        if limit.hasSuffix(":urban") { (kmh, urban) = (50, true) }
        else if limit.hasSuffix(":rural") { kmh = limit.hasPrefix("de:") || limit.hasPrefix("at:") ? 100 : 90 }
        else if limit.hasSuffix(":motorway") { kmh = limit.hasPrefix("de:") ? 0 : 130 }
        else if limit.hasSuffix(":living_street") { (kmh, urban) = (10, true) }
        else {
            kmh = number(limit)
            if limit.contains("mph") { kmh = Int((Double(kmh) * 1.609).rounded()) }
            urban = kmh > 0 && kmh <= 50
        }
        f |= Int32(min(31, max(0, Int((Double(kmh) / 5).rounded())))) << RouteGraph.Flags.speedShift
        let sides = ["both", "left", "right", "yes", "separate"]
        if sides.contains(tag(.sidewalk)) || sides.contains(tag(.sidewalkBoth)) { urban = true }
        for side in [tag(.sidewalkLeft), tag(.sidewalkRight)] where !side.isEmpty && side != "no" { urban = true }
        if tag(.lit) == "yes" && !highway.hasPrefix("motorway") && !highway.hasPrefix("trunk") { urban = true }
        if urban { f |= RouteGraph.Flags.urban }

        // the most specific tag wins
        let rule = [tag(.motorcycle), tag(.motorVehicle), tag(.access)].first { !$0.isEmpty } ?? ""
        f |= Int32(access(rule)) << RouteGraph.Flags.accessShift
        if let kind = Hazard.kind(onWay: tag) { f |= Int32(kind) << RouteGraph.Flags.hazardShift }
        return RouteGraph.Flags(raw: f)
    }

    /// The first number in it.
    static func number(_ s: String) -> Int { Int(s.drop { !$0.isNumber }.prefix { $0.isNumber }.prefix(4)) ?? 0 }

    /// 0 paved, 1 rough, 2 unpaved, 3 bad. Unknown counts as paved.
    static func level(_ surface: String, _ tracktype: String, _ smoothness: String) -> Int {
        var s: Int
        switch surface {
        case "cobblestone", "sett", "unhewn_cobblestone", "cobblestone:flattened", "paving_stones", "concrete:lanes",
             "concrete:plates", "metal", "wood", "grass_paver": s = 1
        case "unpaved", "compacted", "fine_gravel", "gravel", "pebblestone", "dirt", "earth", "ground", "grass", "rock",
             "stone", "woodchips", "salt", "snow", "ice": s = 2
        case "mud", "sand": s = 3
        case "": s = ["grade2", "grade3"].contains(tracktype) ? 2 : ["grade4", "grade5"].contains(tracktype) ? 3 : 0
        default: s = 0
        }
        if ["very_bad", "horrible", "very_horrible", "impassable"].contains(smoothness) { s = 3 }
        if smoothness == "bad" { s = max(s, 1) }
        return s
    }

    static func access(_ v: String) -> Int {
        switch v {
        case "no", "private", "agricultural", "forestry", "delivery", "emergency", "military", "restricted", "bus", "psv": return 2
        case "destination", "customers": return 1
        default: return 0
        }
    }

    static func oneway(_ v: String, motorway: Bool, ring: Bool) -> Int {
        switch v {
        case "yes", "true", "1": return 1
        case "-1", "reverse": return 2
        case "no", "false", "0": return 0
        default: return motorway || ring ? 1 : 0
        }
    }
}
