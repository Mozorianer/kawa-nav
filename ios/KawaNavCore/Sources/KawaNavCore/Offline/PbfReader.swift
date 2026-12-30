import Foundation
#if canImport(CZlib)
import CZlib
#endif

/// Minimal protobuf reader over a byte range. A broken file ends the range early, it never reads beyond it.
struct Pb {
    let b: UnsafePointer<UInt8>
    var pos: Int
    let end: Int

    var more: Bool { pos < end }

    mutating func varint() -> UInt64 {
        var r: UInt64 = 0, shift: UInt64 = 0
        while pos < end {
            let x = b[pos]
            pos += 1
            if shift < 64 { r |= UInt64(x & 0x7f) << shift }
            if x < 0x80 { return r }
            shift += 7
        }
        return r
    }

    mutating func int() -> Int { Int(truncatingIfNeeded: varint()) }

    mutating func sint() -> Int64 {
        let v = varint()
        return Int64(bitPattern: v >> 1) ^ -Int64(bitPattern: v & 1)
    }

    /// The bytes of a length-delimited field.
    mutating func part() -> Pb {
        let n = max(0, min(end - pos, Int(clamping: varint())))
        // the length itself has moved pos
        let from = pos, to = min(end, from + n)
        pos = to
        return Pb(b: b, pos: from, end: to)
    }

    mutating func skip(_ key: Int) {
        switch key & 7 {
        case 0: _ = varint()
        case 1: pos = min(end, pos + 8)
        case 2: _ = part()
        case 5: pos = min(end, pos + 4)
        default: pos = end
        }
    }

    var string: String { String(decoding: UnsafeBufferPointer(start: b + pos, count: end - pos), as: UTF8.self) }
}

/// An OpenStreetMap PBF file: its data blocks, unpacked one at a time. Several threads may read it.
final class PbfFile {
    enum Failure: Error { case broken, compression }

    private let data: NSData
    private(set) var blocks: [(at: Int, size: Int)] = []
    /// Nodes, then ways, then relations, each by id: Geofabrik's files are.
    private(set) var sorted = false

    init(_ url: URL) throws {
        data = try NSData(contentsOf: url, options: .alwaysMapped)
        let b = data.bytes.assumingMemoryBound(to: UInt8.self), n = data.length
        var pos = 0
        while pos + 4 <= n {
            let head = Int(b[pos]) << 24 | Int(b[pos + 1]) << 16 | Int(b[pos + 2]) << 8 | Int(b[pos + 3])
            guard head > 0, pos + 4 + head <= n else { throw Failure.broken }
            var p = Pb(b: b, pos: pos + 4, end: pos + 4 + head), type = "", size = 0
            while p.more {
                let k = p.int()
                if k == 1 << 3 | 2 { type = p.part().string } else if k == 3 << 3 { size = p.int() } else { p.skip(k) }
            }
            let at = pos + 4 + head
            guard size >= 0, at + size <= n else { throw Failure.broken } // a download cut short
            if type == "OSMHeader" {
                sorted = try unpack(at, size) { raw in
                    var h = raw, yes = false
                    while h.more {
                        let k = h.int()
                        if k == 4 << 3 | 2 || k == 5 << 3 | 2 { yes = h.part().string == "Sort.Type_then_ID" || yes } else { h.skip(k) }
                    }
                    return yes
                }
            } else if type == "OSMData" {
                blocks.append((at, size))
            }
            pos = at + size
        }
        if blocks.isEmpty { throw Failure.broken }
    }

    func block<T>(_ i: Int, _ use: (PbfBlock) throws -> T) throws -> T {
        try unpack(blocks[i].at, blocks[i].size) { try use(PbfBlock($0)) }
    }

    /// The blocks that hold something of the kind, in a sorted file. One block may hold the last nodes and the
    /// first ways.
    func blocks(of kind: Int) throws -> Range<Int> {
        func first(_ reached: (ClosedRange<Int>) -> Bool) throws -> Int {
            var lo = 0, hi = blocks.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if reached(try block(mid, { $0.kinds })) { hi = mid } else { lo = mid + 1 }
            }
            return lo
        }
        let from = try first { $0.upperBound >= kind }
        return from..<max(from, try first { $0.lowerBound > kind })
    }

    private func unpack<T>(_ at: Int, _ size: Int, _ use: (Pb) throws -> T) throws -> T {
        var p = Pb(b: data.bytes.assumingMemoryBound(to: UInt8.self), pos: at, end: at + size)
        var rawSize = 0, packed: Pb?
        while p.more {
            let k = p.int()
            switch k >> 3 {
            case 1: return try use(p.part())
            case 2: rawSize = p.int()
            case 3: packed = p.part()
            case 4...7: throw Failure.compression
            default: p.skip(k)
            }
        }
        guard let z = packed, rawSize > 0, rawSize <= 64 << 20, z.end - z.pos > 6 else { throw Failure.broken }
        #if canImport(CZlib)
        let out = UnsafeMutablePointer<UInt8>.allocate(capacity: rawSize)
        defer { out.deallocate() }
        var n = uLongf(rawSize)
        guard uncompress(out, &n, z.b + z.pos, uLong(z.end - z.pos)) == Z_OK, Int(n) == rawSize else { throw Failure.broken }
        return try use(Pb(b: UnsafePointer(out), pos: 0, end: rawSize))
        #else
        return try autoreleasepool {
            // Foundation wants the bare deflate data: without zlib's two bytes before and its checksum after
            let bare = NSData(bytesNoCopy: UnsafeMutableRawPointer(mutating: z.b + z.pos + 2), length: z.end - z.pos - 6, freeWhenDone: false)
            guard let out = try? bare.decompressed(using: .zlib), out.length == rawSize else { throw Failure.broken }
            return try use(Pb(b: out.bytes.assumingMemoryBound(to: UInt8.self), pos: 0, end: rawSize))
        }
        #endif
    }
}

/// The tags the import looks at.
enum OsmKey: Int, CaseIterable {
    case highway, name, ref, oneway, junction, surface, tracktype, smoothness, maxspeed, access
    case motorVehicle, motorcycle, toll, sidewalk, sidewalkBoth, sidewalkLeft, sidewalkRight, lit
    case hazard, railway, ford, trafficCalming, barrier, trafficSign, amenity, brand
    case place, natural, landuse, waterway, tourism, shop, mountainPass, ele, type

    var text: String {
        switch self {
        case .motorVehicle: return "motor_vehicle"
        case .sidewalkBoth: return "sidewalk:both"
        case .sidewalkLeft: return "sidewalk:left"
        case .sidewalkRight: return "sidewalk:right"
        case .trafficCalming: return "traffic_calming"
        case .trafficSign: return "traffic_sign"
        case .mountainPass: return "mountain_pass"
        default: return "\(self)"
        }
    }

    static let byText = Dictionary(uniqueKeysWithValues: allCases.map { ($0.text, $0) })
    static let lengths = Set(allCases.map { $0.text.utf8.count })
}

/// A decoded block: its strings, the scaling of its coordinates and its groups. Only valid while it is read.
struct PbfBlock {
    let groups: [Pb]
    private let strings: [Pb]
    /// Per string: the tag it is, −1 for another one.
    let keys: [Int8]
    private var granularity = 100, latOffset = 0, lonOffset = 0

    init(_ block: Pb) {
        var p = block, groups: [Pb] = [], strings: [Pb] = [], keys: [Int8] = []
        while p.more {
            let k = p.int()
            switch k >> 3 {
            case 1:
                var s = p.part()
                while s.more {
                    let sk = s.int()
                    guard sk >> 3 == 1 else { s.skip(sk); continue }
                    let text = s.part()
                    strings.append(text)
                    let known = OsmKey.lengths.contains(text.end - text.pos) ? OsmKey.byText[text.string] : nil
                    keys.append(Int8(known?.rawValue ?? -1))
                }
            case 2: groups.append(p.part())
            case 17: granularity = p.int()
            case 19: latOffset = p.int()
            case 20: lonOffset = p.int()
            default: p.skip(k)
            }
        }
        self.groups = groups
        self.strings = strings
        self.keys = keys
    }

    func string(_ i: Int) -> String { strings.indices.contains(i) ? strings[i].string : "" }

    func has(_ wanted: [OsmKey]) -> Bool { keys.contains { k in k >= 0 && wanted.contains { $0.rawValue == Int(k) } } }

    /// The kinds of the content, the lowest and the highest: 0 nodes, 1 ways, 2 anything else.
    var kinds: ClosedRange<Int> {
        var low = 2, high = 0
        for g in groups {
            var p = g
            guard p.more else { continue }
            let field = p.int() >> 3, kind = field <= 2 ? 0 : field == 3 ? 1 : 2
            (low, high) = (min(low, kind), max(high, kind))
        }
        return min(low, high)...max(low, high)
    }

    /// Degrees · 1e7 of a raw coordinate.
    func lat7(_ raw: Int64) -> Int32 { Int32(clamping: Int((Double(latOffset + granularity &* Int(raw)) / 100).rounded())) }
    func lon7(_ raw: Int64) -> Int32 { Int32(clamping: Int((Double(lonOffset + granularity &* Int(raw)) / 100).rounded())) }
}

/// The values of the known tags of one way or node, as numbers of the block's strings.
struct OsmTags {
    private var values = [Int32](repeating: -1, count: OsmKey.allCases.count)
    private(set) var any = false

    mutating func clear() {
        guard any else { return }
        for i in values.indices { values[i] = -1 }
        any = false
    }

    mutating func set(_ block: PbfBlock, _ key: Int, _ value: Int) {
        guard block.keys.indices.contains(key), block.keys[key] >= 0 else { return }
        values[Int(block.keys[key])] = Int32(truncatingIfNeeded: value)
        any = true
    }

    func has(_ key: OsmKey) -> Bool { values[key.rawValue] >= 0 }

    func text(_ key: OsmKey, _ block: PbfBlock) -> String {
        let v = values[key.rawValue]
        return v < 0 ? "" : block.string(Int(v))
    }
}
