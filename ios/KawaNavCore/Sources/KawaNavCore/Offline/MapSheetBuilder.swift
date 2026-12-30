import Foundation

/// Writes the sheet of a region (`MapSheet`) from the same extract as its graph: a second look at the file, in
/// rounds, so that the points of the woods never fill the phone's memory.
extension MapImporter {
    /// Points held at a time.
    private static let roundPoints = 12_000_000

    struct Point: Equatable {
        var lat, lon: Int32
    }

    /// `graph` is the region's finished one: its roads give the streets and the view from afar.
    public func writeSheet(roads graph: URL, to target: URL) throws {
        let file = try PbfFile(source)
        let all = 0..<file.blocks.count
        let withNodes = file.sorted ? try file.blocks(of: 0) : all, withWays = file.sorted ? try file.blocks(of: 1) : all
        let withRelations = file.sorted ? try file.blocks(of: 2) : all
        let build = MapSheetBuilder()

        // the areas made of several ways
        var relations: [Relation] = []
        try quietly(withRelations, 0, 0.05) { i in try file.block(i) { MapImporter.relations($0) } } merge: { relations += $0 }
        var members = Set<Int64>()
        for r in relations { members.formUnion(r.ways) }

        // the ways in rounds, with their points
        var fragments: [Int64: [Point]] = [:]
        var next = withWays.lowerBound, first = true
        let end = withWays.upperBound, total = Double(max(1, withWays.count))
        repeat {
            var ways: [Way] = [], refs: [Int64] = []
            let from = next
            while next < end && refs.count < MapImporter.roundPoints {
                try check()
                let to = min(end, next + 16)
                try quietly(next..<to, nil, nil) { i in try file.block(i) { MapImporter.areas($0, members) } } merge: { chunk in
                    for w in chunk.ways {
                        var way = w
                        way.from += refs.count
                        ways.append(way)
                    }
                    refs += chunk.refs
                }
                next = to
                tell(.map, 0.05 + 0.3 * Double(next - withWays.lowerBound) / total)
            }
            if ways.isEmpty && !first { continue }
            var ids = refs.sorted()
            var n = 0
            for i in ids.indices where i == 0 || ids[i] != ids[n - 1] {
                ids[n] = ids[i]
                n += 1
            }
            ids.removeLast(ids.count - n)
            var lat = [Int32](repeating: .min, count: ids.count), lon = lat
            let wantPlaces = first
            try lat.withUnsafeMutableBufferPointer { la in
                try lon.withUnsafeMutableBufferPointer { lo in
                    let (la, lo) = (Pointer(la.baseAddress), Pointer(lo.baseAddress))
                    try ids.withUnsafeBufferPointer { ids in
                        let wanted = ids
                        let share = 0.35 * Double(next - from) / total
                        let start = 0.35 + 0.35 * Double(from - withWays.lowerBound) / total
                        try quietly(withNodes, start, share) { i in
                            try file.block(i) { MapImporter.places($0, wanted, la.p, lo.p, places: wantPlaces) }
                        } merge: { build.places += $0 }
                    }
                }
            }
            for (i, w) in ways.enumerated() {
                if i % 20_000 == 0 { try check() }
                var line: [Point] = []
                line.reserveCapacity(w.count)
                for id in refs[w.from..<(w.from + w.count)] {
                    let k = MapImporter.index(ids, id)
                    if k >= 0, lat[k] != .min { line.append(Point(lat: lat[k], lon: lon[k])) }
                }
                guard let head = line.first else { continue }
                if let p = w.place { build.places.append(.init(kind: p.kind, name: p.name, detail: p.detail, at: head)) }
                if w.shape != 0 { build.add(w.shape, [line]) }
                if members.contains(w.id) { fragments[w.id] = MapSheetBuilder.simple(line, MapSheet.Level.near.tolerance) }
            }
            first = false
        } while next < end

        for r in relations {
            let rings = MapSheetBuilder.rings(r.ways.compactMap { fragments[$0] }, closing: r.shape == MapSheet.Shape.water)
            if !rings.isEmpty { build.add(r.shape, rings) }
        }
        fragments = [:]
        try check()
        tell(.map, 0.75)
        let roads = RouteGraph([graph])
        guard !roads.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        try build.add(roads, check)
        tell(.map, 0.9)
        try build.write(to: target)
        tell(.map, 1)
    }

    /// `each`, with its progress as a part of the map's step.
    private func quietly<T>(_ range: Range<Int>, _ from: Double?, _ size: Double?, read: @escaping (Int) throws -> T, merge: (T) throws -> Void) throws {
        let batch = 16
        var at = range.lowerBound
        while at < range.upperBound {
            try check()
            let n = min(batch, range.upperBound - at), start = at
            var results = [Result<T, Error>?](repeating: nil, count: n)
            results.withUnsafeMutableBufferPointer { out in
                let out = Pointer(out.baseAddress)
                DispatchQueue.concurrentPerform(iterations: n) { i in out.p![i] = Result { try read(start + i) } }
            }
            for r in results { if let r { try merge(try r.get()) } }
            at += n
            if let from, let size { tell(.map, from + size * Double(at - range.lowerBound) / Double(range.count)) }
        }
    }

    // MARK: what the tags say

    struct Relation {
        let shape: UInt8
        let ways: [Int64]
    }

    struct Way {
        let id: Int64
        var from: Int
        let count: Int
        let shape: UInt8
        let place: (kind: MapPlace.Kind, name: String, detail: String)?
    }

    /// The area or line the tags describe, 0 for none to be drawn.
    private static func shape(_ tags: OsmTags, _ block: PbfBlock) -> UInt8 {
        if tags.has(.landuse) {
            switch tags.text(.landuse, block) {
            case "residential", "industrial", "commercial", "retail": return MapSheet.Shape.builtUp
            case "forest": return MapSheet.Shape.wood
            case "reservoir", "basin": return MapSheet.Shape.water
            default: break
            }
        }
        if tags.has(.natural) {
            switch tags.text(.natural, block) {
            case "wood": return MapSheet.Shape.wood
            case "water": return MapSheet.Shape.water
            case "glacier": return MapSheet.Shape.ice
            case "coastline": return MapSheet.Shape.coast
            default: break
            }
        }
        if tags.has(.waterway) {
            switch tags.text(.waterway, block) {
            case "river", "canal": return MapSheet.Shape.river
            case "stream": return MapSheet.Shape.stream
            case "riverbank": return MapSheet.Shape.water
            default: break
            }
        }
        if tags.has(.railway) {
            switch tags.text(.railway, block) {
            case "rail", "narrow_gauge", "light_rail": return MapSheet.Shape.rail
            default: break
            }
        }
        return 0
    }

    /// The place the tags describe.
    private static func place(_ tags: OsmTags, _ block: PbfBlock) -> (kind: MapPlace.Kind, name: String, detail: String)? {
        var kind: MapPlace.Kind?, nameless = false
        if tags.has(.place) {
            switch tags.text(.place, block) {
            case "city": kind = .city
            case "town": kind = .town
            case "village": kind = .village
            case "suburb", "quarter": kind = .suburb
            case "hamlet": kind = .hamlet
            default: break
            }
        }
        if kind == nil, tags.has(.amenity) {
            switch tags.text(.amenity, block) {
            case "fuel": (kind, nameless) = (.fuel, true)
            case "restaurant", "fast_food", "biergarten", "pub": kind = .food
            case "cafe", "ice_cream": kind = .cafe
            case "hospital": kind = .hospital
            case "pharmacy": kind = .pharmacy
            case "toilets": (kind, nameless) = (.toilets, true)
            default: break
            }
        }
        if kind == nil, tags.has(.tourism) {
            switch tags.text(.tourism, block) {
            case "hotel", "guest_house", "motel", "hostel", "alpine_hut": kind = .stay
            case "camp_site": (kind, nameless) = (.camping, true)
            case "viewpoint": (kind, nameless) = (.viewpoint, true)
            case "attraction", "museum": kind = .sight
            default: break
            }
        }
        if kind == nil, tags.has(.shop) {
            switch tags.text(.shop, block) {
            case "motorcycle", "motorcycle_repair", "car_repair", "tyres": kind = .workshop
            default: break
            }
        }
        if kind == nil {
            if tags.text(.mountainPass, block) == "yes" { kind = .pass }
            else if tags.text(.natural, block) == "peak" { kind = .peak }
            else if tags.text(.railway, block) == "station" { kind = .station }
        }
        guard let kind else { return nil }
        let name = kind == .fuel ? stationName(tags, block) : tags.text(.name, block)
        guard nameless || !name.isEmpty else { return nil }
        let height = kind == .pass || kind == .peak ? WayRules.number(tags.text(.ele, block)) : 0
        return (kind, name, height > 0 ? "\(height) m" : "")
    }

    // MARK: reading

    private static func areas(_ block: PbfBlock, _ members: Set<Int64>) -> (ways: [Way], refs: [Int64]) {
        var ways: [Way] = [], refs: [Int64] = []
        var tags = OsmTags()
        for g in block.groups {
            var p = g
            while p.more {
                let k = p.int()
                guard k >> 3 == 3 else { p.skip(k); continue }
                var w = p.part(), id: Int64 = 0, keys: Pb?, values: Pb?, points: Pb?
                while w.more {
                    let k = w.int()
                    switch k {
                    case 1 << 3: id = Int64(w.int())
                    case 2 << 3 | 2: keys = w.part()
                    case 3 << 3 | 2: values = w.part()
                    case 8 << 3 | 2: points = w.part()
                    default: w.skip(k)
                    }
                }
                tags.clear()
                while keys?.more == true, values?.more == true, let key = keys?.int(), let value = values?.int() { tags.set(block, key, value) }
                let shape = tags.any ? shape(tags, block) : 0, place = tags.any ? place(tags, block) : nil, member = members.contains(id)
                guard shape != 0 || place != nil || member, var points else { continue }
                let from = refs.count
                var ref: Int64 = 0
                while points.more && (shape != 0 || member || refs.count == from) {
                    ref &+= points.sint()
                    refs.append(ref)
                }
                ways.append(Way(id: id, from: from, count: refs.count - from, shape: shape, place: place))
            }
        }
        return (ways, refs)
    }

    private static func relations(_ block: PbfBlock) -> [Relation] {
        var out: [Relation] = []
        var tags = OsmTags()
        for g in block.groups {
            var p = g
            while p.more {
                let k = p.int()
                guard k >> 3 == 4 else { p.skip(k); continue }
                var r = p.part(), keys: Pb?, values: Pb?, ids: Pb?, types: Pb?
                while r.more {
                    let k = r.int()
                    switch k {
                    case 2 << 3 | 2: keys = r.part()
                    case 3 << 3 | 2: values = r.part()
                    case 9 << 3 | 2: ids = r.part()
                    case 10 << 3 | 2: types = r.part()
                    default: r.skip(k)
                    }
                }
                tags.clear()
                while keys?.more == true, values?.more == true, let key = keys?.int(), let value = values?.int() { tags.set(block, key, value) }
                guard tags.text(.type, block) == "multipolygon", var ids, var types else { continue }
                let shape = shape(tags, block)
                guard shape != 0, MapSheet.Shape.isArea(shape) else { continue }
                var ways: [Int64] = [], id: Int64 = 0
                while ids.more && types.more {
                    id &+= ids.sint()
                    if types.int() == 1 { ways.append(id) }
                }
                out.append(Relation(shape: shape, ways: ways))
            }
        }
        return out
    }

    private static func places(_ block: PbfBlock, _ wanted: UnsafeBufferPointer<Int64>, _ lat: UnsafeMutablePointer<Int32>?,
                               _ lon: UnsafeMutablePointer<Int32>?, places: Bool) -> [MapSheetBuilder.Entry] {
        var out: [MapSheetBuilder.Entry] = []
        let tagged = places && block.has([.place, .amenity, .tourism, .shop, .mountainPass, .natural, .railway])
        eachNode(block, tagged: tagged, wanted, lat, lon) { tags, la, lo in
            if let p = place(tags, block) { out.append(.init(kind: p.kind, name: p.name, detail: p.detail, at: Point(lat: la, lon: lo))) }
        }
        return out
    }
}

/// Collects shapes and places and writes them.
final class MapSheetBuilder {
    typealias Point = MapImporter.Point

    struct Entry {
        let kind: MapPlace.Kind
        let name: String
        var detail: String
        let at: Point
    }

    var places: [Entry] = []
    private var layers = MapSheet.Level.allCases.map(Layer.init)

    private final class Layer {
        let level: MapSheet.Level
        var bytes: [UInt8] = [], from: [Int32] = [0], pairs: [UInt64] = []

        init(_ level: MapSheet.Level) { self.level = level }

        func add(_ kind: UInt8, _ lines: [[Point]]) {
            put(UInt64(kind))
            var la = 0, lo = 0
            var south = Int32.max, west = Int32.max, north = Int32.min, east = Int32.min
            for line in lines {
                put(UInt64(line.count))
                for p in line {
                    let a = Int((Double(p.lat) / 100).rounded()), b = Int((Double(p.lon) / 100).rounded())
                    sign(a - la)
                    sign(b - lo)
                    (la, lo) = (a, b)
                    (south, north) = (min(south, p.lat), max(north, p.lat))
                    (west, east) = (min(west, p.lon), max(east, p.lon))
                }
            }
            let number = UInt64(from.count - 1)
            from.append(Int32(bytes.count))
            for r in level.row(Double(south) / 1e7)...level.row(Double(north) / 1e7) {
                for c in level.column(Double(west) / 1e7)...level.column(Double(east) / 1e7) {
                    pairs.append(UInt64(MapSheet.Level.id(r, c)) << 32 | number)
                }
            }
        }

        private func put(_ v: UInt64) {
            var v = v
            while v >= 0x80 {
                bytes.append(UInt8(v & 0x7F) | 0x80)
                v >>= 7
            }
            bytes.append(UInt8(v))
        }

        private func sign(_ v: Int) { put(UInt64(bitPattern: Int64(v << 1 ^ v >> 63))) }
    }

    // MARK: shapes

    /// A shape as exact as each distance needs it; what is too small to be seen is left out.
    func add(_ kind: UInt8, _ lines: [[Point]]) {
        var lines = lines
        for level in MapSheet.Level.allCases {
            if kind == MapSheet.Shape.stream && level != .near || kind == MapSheet.Shape.rail && level == .far { return }
            if MapSheet.Shape.isArea(kind) {
                lines = lines.map { MapSheetBuilder.simple($0, level.tolerance) }.filter { $0.count > 3 && MapSheetBuilder.area($0) >= level.smallest / 4 }
                guard lines.contains(where: { MapSheetBuilder.area($0) >= level.smallest }) else { return }
                layers[level.rawValue].add(kind, lines)
            } else {
                for line in lines { addLine(kind, line, level) }
            }
        }
    }

    /// Long lines in pieces: each is found where it is.
    private func addLine(_ kind: UInt8, _ line: [Point], _ level: MapSheet.Level) {
        let s = MapSheetBuilder.simple(line, level.tolerance)
        guard s.count > 1 else { return }
        var i = 0
        while i < s.count - 1 {
            let end = min(s.count - 1, i + 40)
            layers[level.rawValue].add(kind, [Array(s[i...end])])
            i = end
        }
    }

    /// Douglas and Peucker: without the points that are less than so many metres off the line.
    static func simple(_ line: [Point], _ metres: Double) -> [Point] {
        guard line.count > 2 else { return line }
        let ky = 0.0111195, kx = ky * max(0.05, cos(Double(line[0].lat) / 1e7 * .pi / 180))
        var keep = [Bool](repeating: false, count: line.count), stack = [(0, line.count - 1)]
        keep[0] = true
        keep[line.count - 1] = true
        while let (a, b) = stack.popLast() {
            guard b - a > 1 else { continue }
            let ax = Double(line[a].lon), ay = Double(line[a].lat)
            let dx = (Double(line[b].lon) - ax) * kx, dy = (Double(line[b].lat) - ay) * ky, len2 = dx * dx + dy * dy
            var worst = 0.0, at = a
            for i in (a + 1)..<b {
                let x = (Double(line[i].lon) - ax) * kx, y = (Double(line[i].lat) - ay) * ky
                let t = len2 < 1e-9 ? 0 : max(0, min(1, (x * dx + y * dy) / len2))
                let d = (x - t * dx) * (x - t * dx) + (y - t * dy) * (y - t * dy)
                if d > worst { (worst, at) = (d, i) }
            }
            if worst > metres * metres {
                keep[at] = true
                stack.append((a, at))
                stack.append((at, b))
            }
        }
        return line.indices.filter { keep[$0] }.map { line[$0] }
    }

    /// Square metres of a ring.
    static func area(_ ring: [Point]) -> Double {
        guard let o = ring.first else { return 0 }
        let ky = 0.0111195, kx = ky * max(0.05, cos(Double(o.lat) / 1e7 * .pi / 180))
        var sum = 0.0, last = (0.0, 0.0)
        for p in ring {
            let q = ((Double(p.lon) - Double(o.lon)) * kx, (Double(p.lat) - Double(o.lat)) * ky)
            sum += last.0 * q.1 - q.0 * last.1
            last = q
        }
        return abs(sum) / 2
    }

    /// Ways put together to closed rings. One that stays open (it goes on beyond the extract) is left out, or
    /// closed straight.
    static func rings(_ ways: [[Point]], closing: Bool) -> [[Point]] {
        func key(_ p: Point) -> UInt64 { UInt64(UInt32(bitPattern: p.lat)) << 32 | UInt64(UInt32(bitPattern: p.lon)) }
        var out: [[Point]] = [], open: [[Point]] = [], ends: [UInt64: [Int]] = [:]
        for w in ways where w.count > 1 {
            if w[0] == w[w.count - 1] { out.append(w) } else {
                ends[key(w[0]), default: []].append(open.count)
                ends[key(w[w.count - 1]), default: []].append(open.count)
                open.append(w)
            }
        }
        var used = [Bool](repeating: false, count: open.count)
        for i in open.indices where !used[i] {
            used[i] = true
            var ring = open[i]
            while ring[0] != ring[ring.count - 1], let n = ends[key(ring[ring.count - 1])]?.first(where: { !used[$0] }) {
                used[n] = true
                let on = open[n][0] == ring[ring.count - 1] ? open[n] : open[n].reversed()
                ring += on.dropFirst()
            }
            if ring[0] == ring[ring.count - 1] { out.append(ring) } else if closing && ring.count > 3 { out.append(ring + [ring[0]]) }
        }
        return out
    }

    // MARK: roads

    /// The streets as places, the roads for the view from afar and their numbers.
    func add(_ graph: RouteGraph, _ check: () throws -> Void) throws {
        nameTowns()
        let towns = Towns(places)
        var streets: [Street: (length: Double, at: Point)] = [:], numbers: [String: (length: Double, at: Point, ref: String)] = [:]
        for e in 0..<graph.edgeCount {
            if e % 50_000 == 0 { try check() }
            let length = graph.length(e), f = graph.flags(e)
            let n = graph.name(e)
            guard !n.name.isEmpty || !n.ref.isEmpty else { continue }
            var points: [Point] = []
            graph.eachPoint(e) { points.append(Point(lat: $0, lon: $1)) }
            let middle = points[points.count / 2]
            if !n.name.isEmpty && !f.isMotorway {
                let key = Street(name: n.name, town: towns.name(of: middle))
                if length > streets[key]?.length ?? -1 { streets[key] = (length, middle) }
            }
            // one sign for a number in so many kilometres
            if !n.ref.isEmpty && f.roadClass <= 7 && !f.isLink {
                let ref = n.ref.split(separator: ";").first.map(String.init) ?? n.ref
                let key = "\(ref) \(middle.lat / 1_000_000) \(middle.lon / 1_500_000)"
                if ref.count <= 8, length > numbers[key]?.length ?? -1 { numbers[key] = (length, middle, ref) }
            }
        }
        for (s, v) in streets { places.append(Entry(kind: .street, name: s.name, detail: s.town, at: v.at)) }
        for v in numbers.values { places.append(Entry(kind: .roadNumber, name: v.ref, detail: "", at: v.at)) }
        for i in places.indices where !places[i].kind.isSettlement && places[i].detail.isEmpty && places[i].kind != .roadNumber {
            places[i].detail = towns.name(of: places[i].at)
        }
        streets = [:]
        numbers = [:]
        try chains(graph, .middle, upTo: 9, check)
        try chains(graph, .far, upTo: 5, check)
    }

    private struct Street: Hashable { let name, town: String }

    /// A hamlet or part of a town says which town it belongs to.
    private func nameTowns() {
        let towns = Towns(places.filter { $0.kind == .city || $0.kind == .town })
        for i in places.indices where places[i].kind == .hamlet || places[i].kind == .suburb || places[i].kind == .village {
            let town = towns.name(of: places[i].at)
            if town != places[i].name { places[i].detail = town }
        }
    }

    /// The roads up to a class, joined to long lines where they go on alike: those can be made simple.
    private func chains(_ graph: RouteGraph, _ level: MapSheet.Level, upTo most: Int, _ check: () throws -> Void) throws {
        func kind(_ e: Int) -> UInt8 {
            let f = graph.flags(e)
            return MapSheet.Shape.road | UInt8(f.roadClass) | (f.curvy >= 2 && !f.isMotorway ? MapSheet.Shape.winding : 0) | (f.surface >= 2 ? MapSheet.Shape.unpaved : 0)
        }
        var used = [Bool](repeating: false, count: graph.edgeCount), list: [Int] = []
        for e in 0..<graph.edgeCount where !used[e] && graph.flags(e).roadClass <= most && !(level == .far && graph.flags(e).isLink) {
            if e % 50_000 == 0 { try check() }
            used[e] = true
            let k = kind(e)
            func onward(_ s: Int) -> [Coordinate] {
                var out: [Coordinate] = [], s = s
                for _ in 0..<400 {
                    graph.out(graph.to(s), &list)
                    guard let n = list.filter({ !used[$0 >> 1] && kind($0 >> 1) == k })
                        .min(by: { abs(RouteGraph.turn(graph.endBearing(s), graph.startBearing($0))) < abs(RouteGraph.turn(graph.endBearing(s), graph.startBearing($1))) }),
                        abs(RouteGraph.turn(graph.endBearing(s), graph.startBearing(n))) < 60 else { break }
                    used[n >> 1] = true
                    out += graph.points(n).dropFirst()
                    s = n
                }
                return out
            }
            let ahead = onward(e * 2), behind = onward(e * 2 + 1)
            let line = behind.reversed() + graph.points(e * 2) + ahead
            addLine(k, line.map { Point(lat: Int32(($0.latitude * 1e7).rounded()), lon: Int32(($0.longitude * 1e7).rounded())) }, level)
        }
    }

    /// Finds the town a place belongs to: near, and a city reaches further than a village.
    private final class Towns {
        private var cells: [Int: [(at: Point, reach: Double, name: String)]] = [:]
        private var known: [Int: String] = [:]

        init(_ places: [Entry]) {
            for p in places {
                let reach: Double
                switch p.kind {
                case .city: reach = 5
                case .town: reach = 2.2
                case .village: reach = 1
                default: continue
                }
                cells[Towns.cell(p.at.lat, p.at.lon, 1_000_000), default: []].append((p.at, reach, p.name))
            }
        }

        private static func cell(_ lat: Int32, _ lon: Int32, _ size: Double) -> Int {
            Int((Double(lat) / size).rounded(.down)) * 10_000_000 + Int((Double(lon) / size).rounded(.down))
        }

        func name(of p: Point) -> String {
            let fine = Towns.cell(p.lat, p.lon, 30_000)
            if let n = known[fine] { return n }
            let here = Coordinate(lat7: p.lat, lon7: p.lon), home = Towns.cell(p.lat, p.lon, 1_000_000)
            var best = Double.infinity, name = ""
            for dy in -2...2 {
                for dx in -2...2 {
                    for t in cells[home + dy * 10_000_000 + dx] ?? [] {
                        let d = Geo.distance(here, Coordinate(lat7: t.at.lat, lon7: t.at.lon)) / t.reach
                        if d < best { (best, name) = (d, t.name) }
                    }
                }
            }
            known[fine] = name
            return name
        }
    }

    // MARK: writing

    func write(to target: URL) throws {
        // the places by cell, the important ones of each first
        func cell(_ p: Point) -> Int32 {
            MapSheet.Level.id(Int(((Double(p.lat) / 1e7 + 90) / MapSheet.placeCell).rounded(.down)), Int(((Double(p.lon) / 1e7 + 180) / MapSheet.placeCell).rounded(.down)))
        }
        let order = places.indices.map { (cell(places[$0].at), places[$0].kind.rawValue, $0) }.sorted { $0 < $1 }
        var names: [String: Int32] = ["": 0], nameFrom: [Int32] = [0, 0], nameBytes: [UInt8] = []
        func number(_ s: String) -> Int32 {
            if let n = names[s] { return n }
            let n = Int32(names.count)
            names[s] = n
            nameBytes += Array(s.utf8)
            nameFrom.append(Int32(nameBytes.count))
            return n
        }
        var list: [Int32] = [], cells: [Int32] = [], words: [String: [Int32]] = [:]
        for (i, o) in order.enumerated() {
            let p = places[o.2]
            if cells.isEmpty || cells[cells.count - 2] != o.0 { cells += [o.0, Int32(i)] }
            list += [Int32(p.kind.rawValue), p.at.lat, p.at.lon, number(p.name), number(p.detail)]
            if p.kind != .roadNumber { for w in Set(MapSearch.words(p.name)) { words[w, default: []].append(Int32(i)) } }
        }
        let placeCells = cells.count / 2
        cells += [Int32.max, Int32(order.count)]
        let sorted = words.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        var wordFrom: [Int32] = [0], wordBytes: [UInt8] = [], postingFrom: [Int32] = [0], postings: [Int32] = []
        for w in sorted {
            wordBytes += Array(w.utf8)
            wordFrom.append(Int32(wordBytes.count))
            postings += words[w] ?? []
            postingFrom.append(Int32(postings.count))
        }
        words = [:]

        var counts: [Int] = [], parts: [Data] = []
        func put<T>(_ v: [T]) {
            var d = v.withUnsafeBytes { Data($0) }
            while d.count % 4 != 0 { d.append(0) }
            parts.append(d)
        }
        for l in layers {
            l.pairs.sort()
            var cells: [Int32] = [], inCell: [Int32] = []
            inCell.reserveCapacity(l.pairs.count)
            for p in l.pairs {
                let c = Int32(truncatingIfNeeded: p >> 32)
                if cells.isEmpty || cells[cells.count - 2] != c { cells += [c, Int32(inCell.count)] }
                inCell.append(Int32(truncatingIfNeeded: p & 0xFFFF_FFFF))
            }
            l.pairs = []
            counts += [l.from.count - 1, cells.count / 2, inCell.count, l.bytes.count]
            cells += [Int32.max, Int32(inCell.count)]
            put(l.from)
            put(cells)
            put(inCell)
            put(l.bytes)
            (l.bytes, l.from) = ([], [])
        }
        counts += [order.count, placeCells, names.count, nameBytes.count, sorted.count, wordBytes.count, postings.count]
        put(list)
        put(cells)
        put(nameFrom)
        put(nameBytes)
        put(wordFrom)
        put(wordBytes)
        put(postingFrom)
        put(postings)

        var head = [MapSheet.magic, MapSheet.format] + counts.map { Int32($0) }
        head += [Int32](repeating: 0, count: MapSheet.headerInts - head.count)
        let new = target.appendingPathExtension("new")
        try? FileManager.default.removeItem(at: new)
        guard FileManager.default.createFile(atPath: new.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        defer { try? FileManager.default.removeItem(at: new) }
        let file = try FileHandle(forWritingTo: new)
        try file.write(contentsOf: head.withUnsafeBytes { Data($0) })
        for p in parts { try file.write(contentsOf: p) }
        try file.synchronize()
        try file.close()
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: new, to: target)
    }
}
