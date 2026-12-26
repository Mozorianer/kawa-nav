import Foundation

/// The routing graph of the downloaded regions, as written by `RouteGraphBuilder`: one file per region,
/// mapped read-only into memory, the regions numbered one after the other. Where two regions overlap,
/// the junctions they share (the same OSM node) are joined. A port of `RouteGraph.java`, with the
/// places on the roads (hazards, petrol stations) in the same file.
///
/// Edges are undirected; a search moves along states, an edge in one direction: `edge * 2` from a to b,
/// `edge * 2 + 1` from b to a. Safe to read from several threads.
public final class RouteGraph {
    static let magic: Int32 = 0x4B41_5741, format: Int32 = 1
    static let headerInts = 16, edgeInts = 7, placeInts = 4

    /// Road classes in flag order.
    static let classes = ["motorway", "motorway_link", "trunk", "trunk_link", "primary", "primary_link", "secondary",
                          "secondary_link", "tertiary", "tertiary_link", "unclassified", "residential", "living_street", "road"]
    static let motorway = 0, trunk = 2, residential = 11, livingStreet = 12

    /// What is known of an edge.
    struct Flags {
        var raw: Int32

        static let onewayShift: Int32 = 5, curvyShift: Int32 = 8, surfaceShift: Int32 = 10, speedShift: Int32 = 13
        static let accessShift: Int32 = 19, hazardShift: Int32 = 21
        static let roundabout: Int32 = 1 << 7, toll: Int32 = 1 << 12, urban: Int32 = 1 << 18, cobbles: Int32 = 1 << 24

        var roadClass: Int { Int(raw & 0x1F) }
        /// 0 both ways, 1 only from a to b, 2 only from b to a.
        var oneway: Int { Int(raw >> Flags.onewayShift & 3) }
        var isRoundabout: Bool { raw & Flags.roundabout != 0 }
        /// 0 straight ... 3 very winding.
        var curvy: Int { Int(raw >> Flags.curvyShift & 3) }
        /// 0 paved, 1 rough, 2 unpaved, 3 bad.
        var surface: Int { Int(raw >> Flags.surfaceShift & 3) }
        var isToll: Bool { raw & Flags.toll != 0 }
        /// km/h, 0 unknown.
        var maxspeed: Int { Int(raw >> Flags.speedShift & 31) * 5 }
        var isUrban: Bool { raw & Flags.urban != 0 }
        /// 0 open, 1 destination only, 2 closed.
        var access: Int { Int(raw >> Flags.accessShift & 3) }
        /// `Hazard.Kind` of the whole road, 0 for none.
        var hazard: Int { Int(raw >> Flags.hazardShift & 7) }
        var hasCobbles: Bool { raw & Flags.cobbles != 0 }
        var isLink: Bool { roadClass < 10 && roadClass % 2 == 1 }
        var isMotorway: Bool { roadClass <= 1 }
    }

    /// Grid of the spatial index, degrees.
    static let cellDeg = 0.01

    static func cell(_ lat7: Double, _ lon7: Double) -> Int32 {
        Int32((lat7 / 1e7 / cellDeg).rounded(.down) + 9000) * 36001 + Int32((lon7 / 1e7 / cellDeg).rounded(.down) + 18000)
    }

    // MARK: regions

    /// The header's counts, in the order of the file's parts.
    struct Counts {
        var nodes = 0, edges = 0, geometry = 0, cells = 0, cellEdges = 0, places = 0, names = 0, nameBytes = 0

        /// Where each part starts, in bytes: ids, nodes, edges, geometry, adjacency offsets, adjacency, cells,
        /// edges of the cells, places, name offsets, names; last the end.
        var parts: [Int] {
            var at = RouteGraph.headerInts * 4, out = [at]
            for size in [nodes * 8, nodes * 8, edges * RouteGraph.edgeInts * 4, geometry * 4, (nodes + 1) * 4, edges * 8,
                         (cells + 1) * 8, cellEdges * 4, places * RouteGraph.placeInts * 4, (names + 1) * 4, nameBytes] {
                at += size
                out.append(at)
            }
            return out
        }
    }

    final class Region {
        private let data: NSData
        let counts: Counts
        let ids: UnsafePointer<Int64>
        let nodes, edges, geometry, adjacentFrom, adjacent, cells, cellEdges, places, nameFrom: UnsafePointer<Int32>
        private let nameBytes: UnsafePointer<UInt8>
        fileprivate(set) var nodeOff = 0, edgeOff = 0
        /// Rows and columns of the index's grid that hold roads.
        let rows, columns: ClosedRange<Int32>

        init?(_ url: URL) {
            guard let data = try? NSData(contentsOf: url, options: .alwaysMapped), data.length >= RouteGraph.headerInts * 4 else { return nil }
            let head = data.bytes.assumingMemoryBound(to: Int32.self)
            guard head[0] == RouteGraph.magic, head[1] == RouteGraph.format else { return nil }
            let c = Counts(nodes: Int(head[2]), edges: Int(head[3]), geometry: Int(head[4]), cells: Int(head[5]),
                           cellEdges: Int(head[6]), places: Int(head[7]), names: Int(head[8]), nameBytes: Int(head[9]))
            let at = c.parts
            guard at.last == data.length else { return nil }
            let base = data.bytes
            func ints(_ i: Int) -> UnsafePointer<Int32> { (base + at[i]).assumingMemoryBound(to: Int32.self) }
            self.data = data
            counts = c
            ids = (base + at[0]).assumingMemoryBound(to: Int64.self)
            nodes = ints(1)
            edges = ints(2)
            geometry = ints(3)
            adjacentFrom = ints(4)
            adjacent = ints(5)
            cells = ints(6)
            cellEdges = ints(7)
            places = ints(8)
            nameFrom = ints(9)
            nameBytes = (base + at[10]).assumingMemoryBound(to: UInt8.self)
            var west = Int32.max, east = Int32.min
            for i in 0..<c.cells {
                let x = cells[i * 2] % 36001
                west = min(west, x)
                east = max(east, x)
            }
            rows = c.cells > 0 ? cells[0] / 36001...cells[(c.cells - 1) * 2] / 36001 : 0...0
            columns = c.cells > 0 ? west...east : 0...0
        }

        /// "name\tref"
        func name(_ i: Int) -> String {
            let a = Int(nameFrom[i]), b = Int(nameFrom[i + 1])
            return String(decoding: UnsafeBufferPointer(start: nameBytes + a, count: b - a), as: UTF8.self)
        }

        func edgesIn(_ cell: Int32) -> Range<Int>? {
            var lo = 0, hi = counts.cells - 1
            while lo <= hi {
                let mid = (lo + hi) / 2, k = cells[mid * 2]
                if k == cell { return Int(cells[mid * 2 + 1])..<Int(cells[mid * 2 + 3]) }
                if k < cell { lo = mid + 1 } else { hi = mid - 1 }
            }
            return nil
        }
    }

    /// What a search reads of a region all the time: plain values, whose use costs no reference counting,
    /// which several searches at once would fight over.
    struct View {
        let nodes, edges, geometry, adjacentFrom, adjacent: UnsafePointer<Int32>
        let nodeOff, edgeOff: Int
    }

    let regions: [Region]
    private let views: UnsafeMutableBufferPointer<View>
    /// The region of the first node, or edge, of each block of numbers.
    private let nodeBlocks, edgeBlocks: UnsafeMutableBufferPointer<Int32>
    private static let blockShift = 12

    public let nodeCount, edgeCount: Int
    /// Node → the same junction in other regions.
    private var twins: [Int: [Int]] = [:]

    /// Opens the files; those that are none of this format are left out.
    public init(_ files: [URL]) {
        regions = files.compactMap(Region.init)
        var n = 0, e = 0
        for r in regions {
            (r.nodeOff, r.edgeOff) = (n, e)
            n += r.counts.nodes
            e += r.counts.edges
        }
        (nodeCount, edgeCount) = (n, e)
        views = .allocate(capacity: regions.count)
        for (i, r) in regions.enumerated() {
            (views.baseAddress! + i).initialize(to: View(nodes: r.nodes, edges: r.edges, geometry: r.geometry, adjacentFrom: r.adjacentFrom,
                                                         adjacent: r.adjacent, nodeOff: r.nodeOff, edgeOff: r.edgeOff))
        }
        nodeBlocks = RouteGraph.blocks(n, regions.map(\.nodeOff))
        edgeBlocks = RouteGraph.blocks(e, regions.map(\.edgeOff))
        for i in regions.indices {
            for j in regions.indices where j > i && regions[i].rows.overlaps(regions[j].rows) && regions[i].columns.overlaps(regions[j].columns) { join(regions[i], regions[j]) }
        }
    }

    deinit {
        views.deallocate()
        nodeBlocks.deallocate()
        edgeBlocks.deallocate()
    }

    private static func blocks(_ count: Int, _ starts: [Int]) -> UnsafeMutableBufferPointer<Int32> {
        let out = UnsafeMutableBufferPointer<Int32>.allocate(capacity: count >> blockShift + 1)
        var r = 0
        for i in out.indices {
            while r + 1 < starts.count && starts[r + 1] <= i << blockShift { r += 1 }
            (out.baseAddress! + i).initialize(to: Int32(r))
        }
        return out
    }

    public static func isGraph(_ url: URL) -> Bool { Region(url) != nil }

    public var isEmpty: Bool { edgeCount == 0 }

    /// Both lists of ids are sorted.
    private func join(_ a: Region, _ b: Region) {
        var i = 0, j = 0
        while i < a.counts.nodes && j < b.counts.nodes {
            if a.ids[i] < b.ids[j] { i += 1 } else if a.ids[i] > b.ids[j] { j += 1 } else {
                twins[a.nodeOff + i, default: []].append(b.nodeOff + j)
                twins[b.nodeOff + j, default: []].append(a.nodeOff + i)
                i += 1
                j += 1
            }
        }
    }

    @inline(__always) private func region(ofNode n: Int) -> View {
        var i = Int(nodeBlocks[n >> RouteGraph.blockShift])
        while i + 1 < views.count && n >= views[i + 1].nodeOff { i += 1 }
        return views[i]
    }

    @inline(__always) private func region(ofEdge e: Int) -> View {
        var i = Int(edgeBlocks[e >> RouteGraph.blockShift])
        while i + 1 < views.count && e >= views[i + 1].edgeOff { i += 1 }
        return views[i]
    }

    // MARK: nodes and edges

    func lat7(_ node: Int) -> Int32 {
        let r = region(ofNode: node)
        return r.nodes[(node - r.nodeOff) * 2]
    }

    func lon7(_ node: Int) -> Int32 {
        let r = region(ofNode: node)
        return r.nodes[(node - r.nodeOff) * 2 + 1]
    }

    private func field(_ edge: Int, _ i: Int) -> Int32 {
        let r = region(ofEdge: edge)
        return r.edges[(edge - r.edgeOff) * RouteGraph.edgeInts + i]
    }

    func ends(_ edge: Int) -> (a: Int, b: Int) {
        let r = region(ofEdge: edge), p = r.edges + (edge - r.edgeOff) * RouteGraph.edgeInts
        return (Int(p[0]) + r.nodeOff, Int(p[1]) + r.nodeOff)
    }

    /// Metres.
    func length(_ edge: Int) -> Double { Double(field(edge, 2)) / 10 }

    func flags(_ edge: Int) -> Flags { Flags(raw: field(edge, 3)) }

    /// The number of the edge's name within its region: equal numbers are equal names.
    func nameNumber(_ edge: Int) -> Int { Int(field(edge, 6)) }

    func name(_ edge: Int) -> (name: String, ref: String) {
        let r = regions.last { edge >= $0.edgeOff }!
        let parts = r.name(Int(field(edge, 6))).split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
        return (String(parts.first ?? ""), parts.count > 1 ? String(parts[1]) : "")
    }

    // MARK: states

    func to(_ state: Int) -> Int {
        let e = ends(state >> 1)
        return state & 1 == 0 ? e.b : e.a
    }

    func from(_ state: Int) -> Int { to(state ^ 1) }

    /// The oneway rule only: closed roads are the profile's business.
    func allowed(_ state: Int) -> Bool {
        let way = flags(state >> 1).oneway
        return way == 0 || (way == 1) == (state & 1 == 0)
    }

    /// The course when leaving the start of the state, whole degrees.
    func startBearing(_ state: Int) -> Int {
        let b = Int(field(state >> 1, 4))
        return state & 1 == 0 ? b & 0xFFFF : (b >> 16 + 180) % 360
    }

    /// The course when arriving at its end.
    func endBearing(_ state: Int) -> Int {
        let b = Int(field(state >> 1, 4))
        return state & 1 == 0 ? b >> 16 : (b & 0xFFFF + 180) % 360
    }

    static func turn(_ a: Int, _ b: Int) -> Double { Geo.angleDiff(Double(a), Double(b)) }

    /// The states leaving the node, also those of the same junction in a joined region.
    func out(_ node: Int, _ list: inout [Int]) {
        list.removeAll(keepingCapacity: true)
        local(node, &list)
        if regions.count > 1, let others = twins[node] { for n in others { local(n, &list) } }
    }

    private func local(_ node: Int, _ list: inout [Int]) {
        let r = region(ofNode: node), n = node - r.nodeOff
        var i = Int(r.adjacentFrom[n])
        let end = Int(r.adjacentFrom[n + 1])
        while i < end {
            list.append(Int(r.adjacent[i]) + r.edgeOff * 2)
            i += 1
        }
    }

    // MARK: geometry

    func position(_ node: Int) -> Coordinate { Coordinate(lat7: lat7(node), lon7: lon7(node)) }

    /// The points of the state in riding order, both ends included.
    func points(_ state: Int) -> [Coordinate] {
        var out: [Coordinate] = []
        eachPoint(state >> 1) { out.append(Coordinate(lat7: $0, lon7: $1)) }
        return state & 1 == 0 ? out : out.reversed()
    }

    /// The points of the edge from a to b, in 1e-7 degrees.
    @inline(__always) func eachPoint(_ edge: Int, _ use: (Int32, Int32) -> Void) {
        let r = region(ofEdge: edge), p = r.edges + (edge - r.edgeOff) * RouteGraph.edgeInts
        let a = Int(p[0]), b = Int(p[1]), at = Int(p[5])
        use(r.nodes[a * 2], r.nodes[a * 2 + 1])
        if at >= 0 {
            let g = r.geometry + at + 1
            for i in 0..<Int(r.geometry[at]) { use(g[i * 2], g[i * 2 + 1]) }
        }
        use(r.nodes[b * 2], r.nodes[b * 2 + 1])
    }

    // MARK: what a motorcycle would rather not meet

    /// The edges with a speed bump, a cattle grid and the like on them, with the seconds of riding a way
    /// round is worth: those between these places and a good way beside them.
    func obstacles(around places: [Coordinate]) -> [Int: Double] {
        guard !places.isEmpty else { return [:] }
        let lat = places.map(\.latitude), lon = places.map(\.longitude)
        let high = max(lat.max()! - lat.min()!, 0.1) / 2, wide = max(lon.max()! - lon.min()!, 0.1) / 2
        let rows = lat.min()! - high...lat.max()! + high, columns = lon.min()! - wide...lon.max()! + wide
        var out: [Int: Double] = [:], meeting: [Int] = []
        eachPlace { kind, position, _ in
            guard let k = Hazard.Kind(rawValue: kind), rows.contains(position.latitude), columns.contains(position.longitude) else { return }
            let seconds: Double
            switch k {
            case .ford: seconds = 300
            case .slippery: seconds = 60
            case .bump: seconds = 45
            case .cattleGrid: seconds = 30
            case .levelCrossing: seconds = 20
            default: return // game and rocks are everywhere where it is nice
            }
            guard let hit = nearest(position, within: 5, { _, f in RouteProfile.usable(f) }) else { return }
            let ends = self.ends(hit.edge)
            if hit.along > 1 && hit.along < length(hit.edge) - 1 {
                out[hit.edge, default: 0] += seconds
            } else {
                // where roads meet: whoever comes by rides two of them
                self.out(hit.along <= 1 ? ends.a : ends.b, &meeting)
                for s in meeting { out[s >> 1, default: 0] += seconds / 2 }
            }
        }
        return out
    }

    // MARK: the nearest road

    /// A point put on a road.
    struct Snap {
        let edge: Int
        /// Metres from the edge's start to the point.
        let along: Double
        let position: Coordinate
        /// Metres from the place asked for to the road.
        let distance: Double
        /// The road's course there, from a to b.
        let course: Double
    }

    /// The nearest accepted road within `reach` metres; the index is searched in growing rings.
    func nearest(_ p: Coordinate, within reach: Double, _ accept: (Int, Flags) -> Bool) -> Snap? {
        let ky = 111_195.0, kx = ky * max(0.01, cos(p.latitude * .pi / 180))
        let ring = RouteGraph.cellDeg * min(kx, ky), rings = Int((reach / ring).rounded(.up)) + 1
        let home = RouteGraph.cell(p.latitude * 1e7, p.longitude * 1e7)
        var best: Snap?, seen = Set<Int>()
        for d in 0...rings {
            for dy in -d...d {
                for dx in -d...d where max(abs(dx), abs(dy)) == d {
                    for r in regions {
                        guard let list = r.edgesIn(home + Int32(dy) * 36001 + Int32(dx)) else { continue }
                        for i in list {
                            let e = Int(r.cellEdges[i]) + r.edgeOff
                            guard seen.insert(e).inserted, accept(e, flags(e)) else { continue }
                            let s = project(e, p, kx, ky)
                            if s.distance <= reach && s.distance < best?.distance ?? .infinity { best = s }
                        }
                    }
                }
            }
            // a ring further out holds nothing nearer than this
            if let b = best, b.distance < Double(d) * ring { break }
        }
        return best
    }

    private func project(_ edge: Int, _ p: Coordinate, _ kx: Double, _ ky: Double) -> Snap {
        var best = Double.infinity, at = 0.0, along = 0.0, bx = 0.0, by = 0.0, cx = 0.0, cy = 0.0
        var last: (x: Double, y: Double)?
        eachPoint(edge) { la, lo in
            let x = (Double(lo) / 1e7 - p.longitude) * kx, y = (Double(la) / 1e7 - p.latitude) * ky
            if let l = last {
                let dx = x - l.x, dy = y - l.y, len2 = dx * dx + dy * dy
                let t = len2 < 1e-9 ? 0 : max(0, min(1, -(l.x * dx + l.y * dy) / len2))
                let px = l.x + t * dx, py = l.y + t * dy, d = px * px + py * py, len = len2.squareRoot()
                if d < best { (best, at, bx, by, cx, cy) = (d, along + t * len, px, py, dx, dy) }
                along += len
            }
            last = (x, y)
        }
        // costs go by the stored length
        let scale = along > 0 ? length(edge) / along : 1
        let course = atan2(cx, cy) * 180 / .pi
        return Snap(edge: edge, along: at * scale,
                    position: Coordinate(latitude: p.latitude + by / ky, longitude: p.longitude + bx / kx),
                    distance: best.squareRoot(), course: course < 0 ? course + 360 : course)
    }

    /// The road ridden at a place in a direction (degrees), either way along it; nil when there is none.
    func road(at p: Coordinate, course: Double, within reach: Double = 25) -> Snap? {
        let ky = 111_195.0, kx = ky * max(0.01, cos(p.latitude * .pi / 180))
        let home = RouteGraph.cell(p.latitude * 1e7, p.longitude * 1e7)
        var best: Snap?, bestCost = Double.infinity, seen = Set<Int>()
        for dy in -1...1 {
            for dx in -1...1 {
                // a neighbour cell only when the place is near its side
                let fx = p.longitude / RouteGraph.cellDeg, fy = p.latitude / RouteGraph.cellDeg
                let ox = (fx - fx.rounded(.down)) * RouteGraph.cellDeg * kx, oy = (fy - fy.rounded(.down)) * RouteGraph.cellDeg * ky
                if dx < 0 && ox > reach || dx > 0 && RouteGraph.cellDeg * kx - ox > reach { continue }
                if dy < 0 && oy > reach || dy > 0 && RouteGraph.cellDeg * ky - oy > reach { continue }
                for r in regions {
                    guard let list = r.edgesIn(home + Int32(dy) * 36001 + Int32(dx)) else { continue }
                    for i in list {
                        let e = Int(r.cellEdges[i]) + r.edgeOff
                        guard seen.insert(e).inserted else { continue }
                        let s = project(e, p, kx, ky)
                        guard s.distance <= reach else { continue }
                        var off = abs(Geo.angleDiff(s.course, course))
                        let one = flags(e).oneway
                        if one == 0 { off = min(off, 180 - off) } else if one == 2 { off = 180 - off }
                        guard off <= 40 else { continue }
                        let cost = s.distance + off * 0.3
                        if cost < bestCost { (best, bestCost) = (s, cost) }
                    }
                }
            }
        }
        return best
    }
}

extension Coordinate {
    init(lat7: Int32, lon7: Int32) { self.init(latitude: Double(lat7) / 1e7, longitude: Double(lon7) / 1e7) }
}
