import Foundation

/// KawaNav's own map: what a tile shows, in which colours. Black and green like the dash, made for riding: winding
/// roads are green, unpaved ones dashed, and little else is there to look at. It only says what to draw;
/// the app fills and strokes it. Safe to use from several threads.
public final class MapPainter {
    public struct Item {
        /// Lines in points of the tile (0...256, y down).
        public var lines: [[SIMD2<Float>]] = []
        /// Colours as 0xRRGGBB.
        public var fill: UInt32?
        public var stroke: UInt32?
        public var width: Float = 0
        public var dash: [Float] = []
    }

    /// The colours of one look.
    struct Look {
        let ground, builtUp, wood, water, ice, river, rail: UInt32
        let edge, small, tertiary, secondary, primary, motorway, winding, unpaved: UInt32

        static let dark = Look(ground: 0x0A0C0B, builtUp: 0x1F2322, wood: 0x11281A, water: 0x10303B, ice: 0x26343A, river: 0x164453, rail: 0x3C4340,
                               edge: 0x050606, small: 0x454C48, tertiary: 0x69736D, secondary: 0x8A958E, primary: 0xAEB9B2, motorway: 0xE2E9E4,
                               winding: 0x3F9A1F, unpaved: 0xA9743A)
        static let light = Look(ground: 0xF3F5F1, builtUp: 0xE3E6E1, wood: 0xCFE4CA, water: 0xA6D2E4, ice: 0xE4F2F7, river: 0x8CC3DA, rail: 0xB4BAB6,
                                edge: 0xAEB6B0, small: 0xFFFFFF, tertiary: 0xFFFFFF, secondary: 0xF7F9D9, primary: 0xF6E9B0, motorway: 0x5B6660,
                                winding: 0x58B52B, unpaved: 0xB07A3C)
    }

    private let graph: RouteGraph?
    private let sheets: [MapSheet]

    public init(graph: RouteGraph?, sheets: [MapSheet]) {
        self.graph = graph
        self.sheets = sheets
    }

    public static func ground(dark: Bool) -> UInt32 { (dark ? Look.dark : Look.light).ground }

    /// The area of a tile, with a margin for what is drawn over its edge.
    static func bounds(_ z: Int, _ x: Int, _ y: Int, margin: Double = 0.06) -> MapSheet.Bounds {
        let n = pow(2, Double(z))
        func lat(_ v: Double) -> Double { atan(sinh(.pi * (1 - 2 * v / n))) * 180 / .pi }
        return .init(south: lat(Double(y) + 1 + margin), west: (Double(x) - margin) / n * 360 - 180,
                     north: lat(Double(y) - margin), east: (Double(x) + 1 + margin) / n * 360 - 180)
    }

    /// What the tile shows, the lowest first.
    public func tile(z: Int, x: Int, y: Int, dark: Bool) -> [Item] {
        let look = dark ? Look.dark : Look.light, b = MapPainter.bounds(z, x, y)
        let scale = 256 * pow(2, Double(z))
        func point(_ lat: Double, _ lon: Double) -> SIMD2<Float> {
            let s = sin(lat * .pi / 180)
            return .init(Float((lon + 180) / 360 * scale - Double(x) * 256),
                         Float((0.5 - log((1 + s) / (1 - s)) / (4 * .pi)) * scale - Double(y) * 256))
        }

        var areas: [(order: UInt8, item: Item)] = [], thin: [UInt8: Item] = [:], roads: [UInt8: [[SIMD2<Float>]]] = [:]
        let level: MapSheet.Level = z >= 12 ? .near : z >= 9 ? .middle : .far
        for sheet in sheets {
            sheet.eachShape(level, in: b) { kind, lines in
                if kind >= MapSheet.Shape.road && z >= 12 { return }
                let drawn = lines.map { l in l.map { point(Double($0.lat) / 1e5, Double($0.lon) / 1e5) } }
                switch kind {
                case MapSheet.Shape.builtUp: areas.append((1, Item(lines: drawn, fill: look.builtUp)))
                case MapSheet.Shape.wood: areas.append((0, Item(lines: drawn, fill: look.wood)))
                case MapSheet.Shape.ice: areas.append((2, Item(lines: drawn, fill: look.ice)))
                case MapSheet.Shape.water: areas.append((3, Item(lines: drawn, fill: look.water)))
                case MapSheet.Shape.river, MapSheet.Shape.stream, MapSheet.Shape.coast:
                    if kind == MapSheet.Shape.stream && z < 13 { return }
                    let w = kind == MapSheet.Shape.stream ? 0.8 : Float(min(5, max(0.8, pow(1.35, Double(z) - 11))))
                    thin[kind, default: Item(stroke: look.river, width: w)].lines += drawn
                case MapSheet.Shape.rail:
                    if z < 11 { return }
                    thin[kind, default: Item(stroke: look.rail, width: z < 14 ? 1 : 1.6, dash: [5, 2.5])].lines += drawn
                default:
                    if kind >= MapSheet.Shape.road { roads[kind, default: []] += drawn }
                }
            }
        }
        if z >= 12 { near(b, z, &roads, point) }

        var out = areas.sorted { $0.order < $1.order }.map(\.item)
        out += thin.sorted { $0.key < $1.key }.map(\.value)

        // the small roads first, all their edges below all their fillings
        let sorted = roads.sorted { rank($0.key) < rank($1.key) }
        if z >= 11 {
            for (kind, lines) in sorted {
                out.append(Item(lines: lines, stroke: look.edge, width: width(kind, z) + (z >= 14 ? 2 : 1.4)))
            }
        }
        for (kind, lines) in sorted {
            let cls = Int(kind & 31), rough = kind & MapSheet.Shape.unpaved != 0, winding = kind & MapSheet.Shape.winding != 0
            let colour: UInt32
            switch cls {
            case 0...3: colour = look.motorway
            case _ where rough: colour = look.unpaved
            case _ where winding: colour = look.winding
            case 4, 5: colour = look.primary
            case 6, 7: colour = look.secondary
            case 8, 9: colour = look.tertiary
            default: colour = look.small
            }
            let w = width(kind, z)
            out.append(Item(lines: lines, stroke: colour, width: w, dash: rough && z >= 11 ? [max(3, w * 1.6), max(2, w)] : []))
        }
        return out
    }

    private func rank(_ kind: UInt8) -> Int {
        let cls = Int(kind & 31)
        return (20 - cls) * 4 + (kind & MapSheet.Shape.winding != 0 ? 1 : 0)
    }

    private func width(_ kind: UInt8, _ z: Int) -> Float {
        let cls = Int(kind & 31), base: Double
        switch cls {
        case 0, 2: base = 5.5
        case 4: base = 5
        case 6: base = 4.4
        case 8: base = 3.6
        case 1, 3, 5, 7, 9: base = 3
        case 10: base = 2.8
        default: base = 2.2
        }
        let winding = kind & MapSheet.Shape.winding != 0 ? 1.15 : 1
        return Float(max(cls <= 4 ? 1.1 : 0.7, base * winding * pow(1.32, Double(z) - 14)))
    }

    /// The roads themselves, from the graph.
    private func near(_ b: MapSheet.Bounds, _ z: Int, _ roads: inout [UInt8: [[SIMD2<Float>]]], _ point: (Double, Double) -> SIMD2<Float>) {
        guard let graph else { return }
        let most = z >= 13 ? 13 : 10
        graph.eachEdge(in: b) { e in
            let f = graph.flags(e)
            guard f.roadClass <= most else { return }
            var line: [SIMD2<Float>] = []
            graph.eachPoint(e) { la, lo in
                let p = point(Double(la) / 1e7, Double(lo) / 1e7)
                // points closer than can be seen are passed over
                if let l = line.last, abs(l.x - p.x) + abs(l.y - p.y) < 0.4 { return }
                line.append(p)
            }
            if line.count == 1 { line.append(line[0] + SIMD2(0.3, 0)) }
            var kind = MapSheet.Shape.road | UInt8(f.roadClass)
            if f.surface >= 2 { kind |= MapSheet.Shape.unpaved }
            if f.curvy >= 2 && !f.isMotorway && !f.isUrban { kind |= MapSheet.Shape.winding }
            roads[kind, default: []].append(line)
        }
    }

    /// The maps know this place.
    public func covers(_ c: Coordinate) -> Bool { graph?.hasRoads(near: c) ?? false }
}

extension RouteGraph {
    /// Every edge that may touch the bounds, once.
    func eachEdge(in b: MapSheet.Bounds, _ use: (Int) -> Void) {
        let low = RouteGraph.cell(b.south * 1e7, b.west * 1e7), high = RouteGraph.cell(b.north * 1e7, b.east * 1e7)
        let rows = low / 36001...max(low / 36001, high / 36001), columns = low % 36001...max(low % 36001, high % 36001)
        for r in regions where r.rows.overlaps(rows) && r.columns.overlaps(columns) {
            var seen = Set<Int32>()
            for row in rows {
                for column in columns {
                    guard let list = r.edgesIn(row * 36001 + column) else { continue }
                    for i in list where seen.insert(r.cellEdges[i]).inserted { use(Int(r.cellEdges[i]) + r.edgeOff) }
                }
            }
        }
    }

    /// There is a road within some kilometres.
    func hasRoads(near c: Coordinate) -> Bool {
        let home = RouteGraph.cell(c.latitude * 1e7, c.longitude * 1e7)
        for d in 0...4 as ClosedRange<Int32> {
            for dy in -d...d {
                for dx in -d...d where max(abs(dx), abs(dy)) == d {
                    if regions.contains(where: { $0.edgesIn(home + dy * 36001 + dx) != nil }) { return true }
                }
            }
        }
        return false
    }

    /// The name of the road at a place, empty when it has none.
    public func roadName(at c: Coordinate) -> String? {
        nearest(c, within: 400) { _, f in RouteProfile.usable(f) }.map { let n = name($0.edge); return n.name.isEmpty ? n.ref : n.name }
    }
}
