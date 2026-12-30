import Foundation

/// A place of the offline map: a town, a street, a pass, somewhere to eat.
public struct MapPlace: Equatable {
    public enum Kind: Int, CaseIterable {
        case city = 1, town, village, suburb, hamlet, street, peak, pass
        case fuel, food, cafe, stay, camping, viewpoint, sight, hospital, pharmacy, toilets, workshop, station
        /// The number of a road, for the map only.
        case roadNumber

        public var isSettlement: Bool { rawValue <= Kind.hamlet.rawValue }

        /// How large the map writes its name, in points.
        public var textSize: Double {
            switch self {
            case .city: 16
            case .town: 13
            case .village: 12
            default: 11
            }
        }
    }

    public let kind: Kind
    /// Empty for one that has none: a petrol station, a viewpoint.
    public let name: String
    /// The town of a street or a café, the height of a pass.
    public let detail: String
    public let position: Coordinate

    public init(kind: Kind, name: String, detail: String, position: Coordinate) {
        self.kind = kind
        self.name = name
        self.detail = detail
        self.position = position
    }
}

/// What a region's map shows and knows besides its roads: woods, water, built-up areas and railways to draw,
/// roads made simple for a look from far away, and the names to search for. Written by `MapSheetBuilder`
/// next to the graph and mapped read-only into memory. Safe to read from several threads.
public final class MapSheet {
    static let magic: Int32 = 0x4B41_5748, format: Int32 = 1
    static let headerInts = 32, placeInts = 5

    /// What a shape is. A road has the class and `winding` or `unpaved` in the same byte.
    enum Shape {
        static let builtUp: UInt8 = 1, wood: UInt8 = 2, water: UInt8 = 3, ice: UInt8 = 4
        static let river: UInt8 = 10, stream: UInt8 = 11, rail: UInt8 = 12, coast: UInt8 = 13
        static let road: UInt8 = 128, winding: UInt8 = 64, unpaved: UInt8 = 32
        static func isArea(_ s: UInt8) -> Bool { s < 10 }
    }

    /// How exact shapes are, for near, middle and far. The grid's cells in degrees.
    enum Level: Int, CaseIterable {
        case near, middle, far

        var cell: Double { [0.03, 0.25, 2][rawValue] }
        /// Metres a line may be off.
        var tolerance: Double { [4, 40, 250][rawValue] }
        /// Square metres an area has to have.
        var smallest: Double { [1500, 60_000, 2_500_000][rawValue] }

        func row(_ lat: Double) -> Int { Int(((lat + 90) / cell).rounded(.down)) }
        func column(_ lon: Double) -> Int { Int(((lon + 180) / cell).rounded(.down)) }
        static func id(_ row: Int, _ column: Int) -> Int32 { Int32(row * 100_000 + column) }
    }

    /// Cells of the places' grid, degrees.
    static let placeCell = 0.05

    public struct Bounds {
        public var south, west, north, east: Double

        public init(south: Double, west: Double, north: Double, east: Double) {
            (self.south, self.west, self.north, self.east) = (south, west, north, east)
        }

        func contains(_ c: Coordinate) -> Bool { c.latitude >= south && c.latitude <= north && c.longitude >= west && c.longitude <= east }
    }

    private struct Layer {
        let shapes: Int, cells: Int
        let from, cell, inCell: UnsafePointer<Int32>
        let bytes: UnsafePointer<UInt8>
    }

    private let data: NSData
    private var layers: [Layer] = []
    let placeCount: Int
    private let placeCells: Int
    private let places, cell: UnsafePointer<Int32>
    private let names, words: Texts
    private let postingFrom, postings: UnsafePointer<Int32>

    /// Texts one after the other, and where each starts.
    struct Texts {
        let count: Int
        let from: UnsafePointer<Int32>
        let bytes: UnsafePointer<UInt8>

        func raw(_ i: Int) -> UnsafeBufferPointer<UInt8> {
            .init(start: bytes + Int(from[i]), count: Int(from[i + 1] - from[i]))
        }
        subscript(i: Int) -> String { String(decoding: raw(i), as: UTF8.self) }
    }

    /// The parts of the file in their order, in bytes each. Every one starts at a multiple of four.
    static func sizes(_ c: [Int]) -> [Int] {
        var out: [Int] = []
        for l in 0..<3 { // shapes, cells, shapes of the cells, bytes
            let at = l * 4
            out += [(c[at] + 1) * 4, (c[at + 1] + 1) * 8, c[at + 2] * 4, (c[at + 3] + 3) / 4 * 4]
        }
        // places, their cells, names, bytes of them, words, bytes of them, postings
        return out + [c[12] * placeInts * 4, (c[13] + 1) * 8, (c[14] + 1) * 4, (c[15] + 3) / 4 * 4,
                      (c[16] + 1) * 4, (c[17] + 3) / 4 * 4, (c[16] + 1) * 4, c[18] * 4]
    }

    public init?(_ url: URL) {
        guard let data = try? NSData(contentsOf: url, options: .alwaysMapped), data.length >= MapSheet.headerInts * 4 else { return nil }
        let head = data.bytes.assumingMemoryBound(to: Int32.self)
        guard head[0] == MapSheet.magic, head[1] == MapSheet.format else { return nil }
        let c = (0..<19).map { Int(head[2 + $0]) }
        guard c.allSatisfy({ $0 >= 0 }) else { return nil }
        var at = [MapSheet.headerInts * 4]
        for s in MapSheet.sizes(c) { at.append(at[at.count - 1] + s) }
        guard at[at.count - 1] == data.length else { return nil }
        let base = data.bytes
        func ints(_ i: Int) -> UnsafePointer<Int32> { (base + at[i]).assumingMemoryBound(to: Int32.self) }
        func bytes(_ i: Int) -> UnsafePointer<UInt8> { (base + at[i]).assumingMemoryBound(to: UInt8.self) }
        self.data = data
        for l in 0..<3 {
            layers.append(Layer(shapes: c[l * 4], cells: c[l * 4 + 1], from: ints(l * 4), cell: ints(l * 4 + 1), inCell: ints(l * 4 + 2), bytes: bytes(l * 4 + 3)))
        }
        placeCount = c[12]
        placeCells = c[13]
        places = ints(12)
        cell = ints(13)
        names = Texts(count: c[14], from: ints(14), bytes: bytes(15))
        words = Texts(count: c[16], from: ints(16), bytes: bytes(17))
        postingFrom = ints(18)
        postings = ints(19)
    }

    /// The entries of a cell in a sorted list of (cell, first entry).
    private static func find(_ id: Int32, _ list: UnsafePointer<Int32>, _ count: Int) -> Range<Int>? {
        var lo = 0, hi = count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2, k = list[mid * 2]
            if k == id { return Int(list[mid * 2 + 1])..<Int(list[mid * 2 + 3]) }
            if k < id { lo = mid + 1 } else { hi = mid - 1 }
        }
        return nil
    }

    // MARK: shapes

    /// Hands out every shape that may touch the bounds: what it is, and its lines in 1e-5 degrees.
    func eachShape(_ level: Level, in b: Bounds, _ use: (UInt8, [[(lat: Int32, lon: Int32)]]) -> Void) {
        let layer = layers[level.rawValue]
        guard layer.cells > 0 else { return }
        var seen = Set<Int32>()
        for row in level.row(b.south)...max(level.row(b.south), level.row(b.north)) {
            for column in level.column(b.west)...max(level.column(b.west), level.column(b.east)) {
                guard let list = MapSheet.find(Level.id(row, column), layer.cell, layer.cells) else { continue }
                for i in list where seen.insert(layer.inCell[i]).inserted {
                    let n = Int(layer.inCell[i])
                    var p = Pb(b: layer.bytes, pos: Int(layer.from[n]), end: Int(layer.from[n + 1]))
                    guard p.more else { continue }
                    let kind = UInt8(truncatingIfNeeded: p.int())
                    var lines: [[(lat: Int32, lon: Int32)]] = [], la: Int64 = 0, lo: Int64 = 0
                    while p.more {
                        let count = min(p.int(), p.end - p.pos)
                        var line: [(lat: Int32, lon: Int32)] = []
                        line.reserveCapacity(max(0, count))
                        for _ in 0..<max(0, count) {
                            la &+= p.sint()
                            lo &+= p.sint()
                            line.append((Int32(truncatingIfNeeded: la), Int32(truncatingIfNeeded: lo)))
                        }
                        lines.append(line)
                    }
                    use(kind, lines)
                }
            }
        }
    }

    // MARK: places

    func position(_ i: Int) -> Coordinate { Coordinate(lat7: places[i * MapSheet.placeInts + 1], lon7: places[i * MapSheet.placeInts + 2]) }
    func kind(_ i: Int) -> MapPlace.Kind { MapPlace.Kind(rawValue: Int(places[i * MapSheet.placeInts])) ?? .street }
    private func nameNumber(_ i: Int) -> Int { Int(places[i * MapSheet.placeInts + 3]) }
    private func detailNumber(_ i: Int) -> Int { Int(places[i * MapSheet.placeInts + 4]) }

    func place(_ i: Int) -> MapPlace {
        MapPlace(kind: kind(i), name: names[nameNumber(i)], detail: names[detailNumber(i)], position: position(i))
    }

    func eachPlace(in b: Bounds, _ use: (Int) -> Void) {
        let row = { (v: Double) in Int(((v + 90) / MapSheet.placeCell).rounded(.down)) }
        let column = { (v: Double) in Int(((v + 180) / MapSheet.placeCell).rounded(.down)) }
        for r in row(b.south)...max(row(b.south), row(b.north)) {
            for c in column(b.west)...max(column(b.west), column(b.east)) {
                guard let list = MapSheet.find(Level.id(r, c), cell, placeCells) else { continue }
                for i in list where b.contains(position(i)) { use(i) }
            }
        }
    }

    /// The words that begin with the bytes.
    private func words(beginning with: [UInt8]) -> Range<Int> {
        func first(_ after: (UnsafeBufferPointer<UInt8>) -> Bool) -> Int {
            var lo = 0, hi = words.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if after(words.raw(mid)) { hi = mid } else { lo = mid + 1 }
            }
            return lo
        }
        let from = first { !$0.lexicographicallyPrecedes(with) }
        return from..<max(from, first { !$0.lexicographicallyPrecedes(with) && !$0.starts(with: with) })
    }

    /// Entries that have every word of the search in their name or their town, at least one in the name.
    func matches(_ tokens: [String], most: Int = 60_000) -> [(place: Int, extra: Int)] {
        var out: [(place: Int, extra: Int)] = [], seen = Set<Int32>(), folded: [Int: [String]] = [:]
        func words(of name: Int) -> [String] {
            if let w = folded[name] { return w }
            let w = MapSearch.words(names[name])
            folded[name] = w
            return w
        }
        for token in tokens {
            var looked = 0
            for w in self.words(beginning: Array(token.utf8)) where looked < most {
                for p in Int(postingFrom[w])..<Int(postingFrom[w + 1]) {
                    looked += 1
                    guard seen.insert(postings[p]).inserted else { continue }
                    let i = Int(postings[p])
                    let own = words(of: nameNumber(i)), town = tokens.count > 1 ? words(of: detailNumber(i)) : []
                    guard tokens.allSatisfy({ t in own.contains { $0.hasPrefix(t) } || town.contains { $0.hasPrefix(t) } }) else { continue }
                    // the words of the name nobody asked for, a word only begun counts half
                    let extra = own.reduce(0) { n, word in n + (tokens.contains(word) ? 0 : tokens.contains { word.hasPrefix($0) } ? 1 : 2) }
                    out.append((i, extra))
                }
            }
        }
        return out
    }
}

/// Searching the offline maps.
public enum MapSearch {
    /// "Bad Tölzer Str." → bad, tolzer, str: lower case, without accents, ß as ss. Also what is typed as "toelz".
    static func words(_ text: String) -> [String] {
        var out: [String] = [], word = ""
        let plain = text.unicodeScalars.allSatisfy(\.isASCII) ? text : text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        for c in plain.lowercased().unicodeScalars {
            switch c {
            case "a"..."z", "0"..."9": word.unicodeScalars.append(c)
            case "ß": word += "ss"
            case "ø": word += "o"
            case "æ": word += "ae"
            case "œ": word += "oe"
            case "ł": word += "l"
            case "đ", "ð": word += "d"
            case "\u{300}"..."\u{36F}": break
            case _ where c.properties.isAlphabetic || c.properties.numericType != nil: word.unicodeScalars.append(c)
            default:
                if !word.isEmpty { out.append(word) }
                word = ""
            }
        }
        if !word.isEmpty { out.append(word) }
        return out
    }

    /// "Muenchen" for "München", which the maps hold as "munchen".
    private static func umlauts(_ word: String) -> String? {
        let w = word.replacingOccurrences(of: "ae", with: "a").replacingOccurrences(of: "oe", with: "o").replacingOccurrences(of: "ue", with: "u")
        return w == word ? nil : w
    }

    /// The places that fit the text best, near ones first among equals. A house number or postcode the maps do not
    /// know is passed over.
    public static func find(_ text: String, near: Coordinate?, in sheets: [MapSheet], most: Int = 20) -> [MapPlace] {
        let all = words(text)
        guard !all.isEmpty, all.joined().count >= 2 else { return [] }
        let said = all.filter { !($0.first?.isNumber ?? false) }
        var tries = [all]
        if !said.isEmpty && said.count < all.count { tries.append(said) }
        tries += tries.compactMap { t in
            let u = t.map { umlauts($0) ?? $0 }
            return u == t ? nil : u
        }
        for tokens in tries {
            var found: [(place: MapPlace, score: Double)] = []
            for sheet in sheets {
                var hits: [(i: Int, score: Double)] = sheet.matches(tokens).map { m in
                    let k = sheet.kind(m.place)
                    var score = weight(k) + Double(m.extra) * 0.8
                    if let near { score += 0.9 * log2(1 + Geo.distance(near, sheet.position(m.place)) / 5000) }
                    return (m.place, score)
                }
                hits.sort { $0.score < $1.score }
                found += hits.prefix(most * 3).map { (sheet.place($0.i), $0.score) }
            }
            if found.isEmpty { continue }
            found.sort { $0.score < $1.score }
            var out: [MapPlace] = []
            for f in found where out.count < most {
                // maps overlap at the borders, and a café is drawn as a point and as a house
                if !out.contains(where: { $0.name == f.place.name && ($0.kind == f.place.kind) && Geo.distance($0.position, f.place.position) < 400 }) {
                    out.append(f.place)
                }
            }
            return out
        }
        return []
    }

    private static func weight(_ k: MapPlace.Kind) -> Double {
        switch k {
        case .city: return 0
        case .town: return 1.5
        case .village: return 3
        case .suburb, .hamlet, .pass, .peak: return 4
        case .street: return 4.5
        default: return 4
        }
    }

    /// The places of these kinds around, the nearest first.
    public static func around(_ c: Coordinate, _ kinds: Set<MapPlace.Kind>, within metres: Double, in sheets: [MapSheet], most: Int = 30) -> [(place: MapPlace, metres: Double)] {
        let high = metres / 111_195, wide = high / max(0.1, cos(c.latitude * .pi / 180))
        let b = MapSheet.Bounds(south: c.latitude - high, west: c.longitude - wide, north: c.latitude + high, east: c.longitude + wide)
        var hits: [(sheet: MapSheet, i: Int, metres: Double)] = []
        for s in sheets {
            s.eachPlace(in: b) { i in
                guard kinds.contains(s.kind(i)) else { return }
                let d = Geo.distance(c, s.position(i))
                if d <= metres { hits.append((s, i, d)) }
            }
        }
        hits.sort { $0.metres < $1.metres }
        var out: [(place: MapPlace, metres: Double)] = []
        for h in hits where out.count < most {
            let p = h.sheet.place(h.i)
            if !out.contains(where: { $0.place.kind == p.kind && Geo.distance($0.place.position, p.position) < 60 }) { out.append((p, h.metres)) }
        }
        return out
    }

    /// A square of the world whose names are chosen together: they stay the same however the map is moved.
    public struct Block: Hashable {
        /// Twice the zoom level, whole.
        let zoom2: Int
        let x: Int, y: Int
        /// The map is turned: names stay upright, so they keep apart on every side.
        let turned: Bool

        var tile: Int { zoom2 / 2 }
    }

    private static let shown: [(from: Double, kinds: [MapPlace.Kind])] = [
        (0, [.city]), (7.5, [.town]), (10, [.pass, .roadNumber]), (11, [.village]), (11.5, [.peak, .viewpoint]),
        (12.5, [.fuel, .suburb, .hamlet]), (14, [.workshop, .cafe, .food, .stay, .camping, .sight, .hospital, .station]),
    ]

    /// The squares that make up an area.
    public static func blocks(in b: MapSheet.Bounds, zoom: Double, turned: Bool = false) -> [Block] {
        let zoom2 = max(0, Int((zoom * 2).rounded(.down))), n = pow(2, Double(zoom2 / 2)), last = Int(n) - 1
        func y(_ lat: Double) -> Int {
            let s = sin(max(-85, min(85, lat)) * .pi / 180)
            return max(0, min(last, Int((0.5 - log((1 + s) / (1 - s)) / (4 * .pi)) * n)))
        }
        func x(_ lon: Double) -> Int { max(0, min(last, Int((lon + 180) / 360 * n))) }
        var out: [Block] = []
        for r in y(b.north)...max(y(b.north), y(b.south)) {
            for c in x(b.west)...max(x(b.west), x(b.east)) { out.append(Block(zoom2: zoom2, x: c, y: r, turned: turned)) }
        }
        return out
    }

    /// The names of a square, the most important first, none over another.
    public static func labels(of block: Block, sheets: [MapSheet]) -> [MapPlace] {
        let zoom = Double(block.zoom2) / 2, points = 256 * pow(2, zoom)
        // what stands just outside counts too: the square beside it finds the same there
        let side = 256 * pow(2, zoom - Double(block.tile))
        let around = MapPainter.bounds(block.tile, block.x, block.y, margin: 200 / side), own = MapPainter.bounds(block.tile, block.x, block.y, margin: 0)
        var byKind: [MapPlace.Kind: [(MapSheet, Int)]] = [:]
        for s in sheets { s.eachPlace(in: around) { byKind[s.kind($0), default: []].append((s, $0)) } }

        struct Taken { let x, y, w, h: Double, number: String? }
        var taken: [Taken] = [], out: [MapPlace] = []
        for k in shown.filter({ zoom >= $0.from }).flatMap(\.kinds) {
            for (s, i) in byKind[k] ?? [] {
                let at = s.position(i), sn = sin(at.latitude * .pi / 180)
                let x = (at.longitude + 180) / 360 * points, y = (0.5 - log((1 + sn) / (1 - sn)) / (4 * .pi)) * points
                // the ground a name takes, before the name itself is read: most find none left
                func free(_ w: Double, _ h: Double, _ number: String?) -> Bool {
                    !taken.contains { t in
                        let dx = abs(t.x - x), dy = abs(t.y - y), gw = (t.w + w) / 2 + 14, gh = (t.h + h) / 2 + 12
                        if number != nil && t.number == number && dx < 180 && dy < 180 { return true }
                        return block.turned ? dx * dx + dy * dy < gw * gw * 0.8 : dx < gw && dy < gh
                    }
                }
                guard free(20, 14, nil) else { continue }
                let p = s.place(i), size = k.textSize, letters = Double(min(26, k == .fuel ? 0 : p.name.count))
                let sign = k.isSettlement || k == .roadNumber ? 0 : 20.0
                let w = max(sign, letters * size * 0.56 + 8), h = sign + (letters > 0 ? size * 1.25 + 4 : 0)
                let number = k == .roadNumber ? p.name : nil
                guard free(w, h, number) else { continue }
                taken.append(Taken(x: x, y: y, w: w, h: h, number: number))
                if at.latitude > own.south && at.latitude <= own.north && at.longitude >= own.west && at.longitude < own.east { out.append(p) }
            }
        }
        return out
    }

    /// The names of an area.
    public static func labels(in b: MapSheet.Bounds, zoom: Double, sheets: [MapSheet], turned: Bool = false) -> [MapPlace] {
        blocks(in: b, zoom: zoom, turned: turned).flatMap { labels(of: $0, sheets: sheets) }.filter { b.contains($0.position) }
    }
}
