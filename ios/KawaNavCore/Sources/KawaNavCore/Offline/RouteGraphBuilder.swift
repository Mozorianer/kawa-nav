import Foundation

/// Cuts the roads at their junctions into edges, each with its length, attributes and bends, and writes
/// the file `RouteGraph` maps. A port of `RouteGraphBuilder.java`.
final class RouteGraphBuilder {
    /// A cell this wide with this many kilometres of residential streets, or this many junctions, is built-up.
    static let townDeg = 0.005, townStreetKm: Float = 1.5, townJunctions = 6
    /// Junctions within so many metres of a point of the road that mark a village.
    static let nearJunctions = 5, nearM = 300.0

    private let ids: [Int64], shared: [Bool], lat: [Int32], lon: [Int32]
    /// Per edge as in the file, its ends still as numbers of points.
    private var edges: [Int32] = [], geometry: [Int32] = []
    private var tower: [Bool]
    private var streets: [Int64: Float] = [:]

    init(ids: [Int64], shared: [Bool], lat: [Int32], lon: [Int32]) {
        (self.ids, self.shared, self.lat, self.lon) = (ids, shared, lat, lon)
        tower = [Bool](repeating: false, count: ids.count)
    }

    static func townCell(_ la: Int32, _ lo: Int32) -> Int64 {
        Int64((Double(la) / 1e7 / townDeg).rounded(.down)) << 32 | Int64((Double(lo) / 1e7 / townDeg).rounded(.down)) & 0xFFFF_FFFF
    }

    func add(_ road: MapImporter.Road, _ refs: ArraySlice<Int64>) {
        // where the extract ends the road is cut, not joined with a straight line
        var piece: [Int] = []
        for id in refs {
            let i = MapImporter.index(ids, id)
            if i >= 0, lat[i] != .min {
                if piece.last != i { piece.append(i) }
            } else {
                add(piece, road)
                piece = []
            }
        }
        add(piece, road)
    }

    private func add(_ p: [Int], _ road: MapImporter.Road) {
        let n = p.count
        guard n >= 2 else { return }
        let ky = 111_195.0, kx = ky * cos(Double(lat[p[0]]) / 1e7 * .pi / 180)
        let x = p.map { Double(lon[$0]) / 1e7 * kx }, y = p.map { Double(lat[$0]) / 1e7 * ky }
        var along = [Double](repeating: 0, count: n)
        for i in 1..<n { along[i] = along[i - 1] + hypot(x[i] - x[i - 1], y[i] - y[i - 1]) }
        let cls = road.flags.roadClass
        if cls == RouteGraph.residential || cls == RouteGraph.livingStreet {
            for i in 1..<n { streets[RouteGraphBuilder.townCell(lat[p[i]], lon[p[i]]), default: 0] += Float((along[i] - along[i - 1]) / 1000) }
        }
        let junctions = p.indices.filter { shared[p[$0]] }.map { along[$0] }
        func course(_ i: Int) -> Int32 {
            let d = atan2(x[i + 1] - x[i], y[i + 1] - y[i]) * 180 / .pi
            return Int32((d < 0 ? d + 360 : d).rounded()) % 360
        }
        var s = 0
        for i in 1..<n where i == n - 1 || shared[p[i]] {
            var flags = road.flags
            if !flags.isRoundabout && !flags.isMotorway {
                let middle = (along[s] + along[i]) / 2
                if junctions.filter({ abs($0 - middle) <= RouteGraphBuilder.nearM }).count >= RouteGraphBuilder.nearJunctions {
                    flags.raw |= RouteGraph.Flags.urban
                }
            }
            let inner = i - s - 1
            edges += [Int32(p[s]), Int32(p[i]), Int32(max(1, min(2e8, ((along[i] - along[s]) * 10).rounded()))), flags.raw,
                      course(s) | course(i - 1) << 16, inner == 0 ? -1 : Int32(geometry.count), Int32(road.name)]
            if inner > 0 {
                geometry.append(Int32(inner))
                for k in (s + 1)..<i {
                    geometry.append(lat[p[k]])
                    geometry.append(lon[p[k]])
                }
            }
            tower[p[s]] = true
            tower[p[i]] = true
            s = i
        }
    }

    // MARK: writing it

    /// The number of edges.
    func write(to target: URL, names: inout MapImporter.Names, places: [MapImporter.Place],
               progress: (MapImporter.Step, Double) throws -> Void) throws -> Int {
        let ints = RouteGraph.edgeInts, count = edges.count / ints
        // the junctions, numbered in the order of their ids
        var number = [Int32](repeating: -1, count: ids.count), nodeIds: [Int64] = [], nodes: [Int32] = []
        for i in ids.indices where tower[i] {
            number[i] = Int32(nodeIds.count)
            nodeIds.append(ids[i])
            nodes.append(lat[i])
            nodes.append(lon[i])
        }
        let nodeCount = nodeIds.count
        var from = [Int32](repeating: 0, count: nodeCount + 1)
        for e in 0..<count {
            let at = e * ints
            let a = number[Int(edges[at])], b = number[Int(edges[at + 1])]
            edges[at] = a
            edges[at + 1] = b
            from[Int(a) + 1] += 1
            from[Int(b) + 1] += 1
        }
        number = []
        for i in 0..<nodeCount { from[i + 1] += from[i] }
        var adjacent = [Int32](repeating: 0, count: count * 2), next = from
        for e in 0..<count {
            for side in 0...1 {
                let n = Int(edges[e * ints + side])
                adjacent[Int(next[n])] = Int32(e * 2 + side)
                next[n] += 1
            }
        }
        next = []
        try progress(.building, 0.8)

        // the spatial index: cell and edge as one number, sorted
        var pairs: [UInt64] = []
        pairs.reserveCapacity(count * 3 / 2)
        for e in 0..<count { cells(of: e, nodes, &pairs) }
        pairs.sort()
        var cells: [Int32] = [], cellEdges: [Int32] = []
        for (i, p) in pairs.enumerated() where i == 0 || p != pairs[i - 1] {
            let cell = Int32(truncatingIfNeeded: p >> 32)
            if cells.isEmpty || cells[cells.count - 2] != cell {
                cells.append(cell)
                cells.append(Int32(cellEdges.count))
            }
            cellEdges.append(Int32(truncatingIfNeeded: p & 0xFFFF_FFFF))
        }
        pairs = []
        let cellCount = cells.count / 2
        cells += [Int32.max, Int32(cellEdges.count)]
        try progress(.building, 0.9)

        var spots: [Int32] = []
        for p in places { spots += [Int32(p.kind), p.lat, p.lon, p.name.isEmpty ? 0 : Int32(names.number(p.name + "\t"))] }
        var nameFrom: [Int32] = [0], nameBytes: [UInt8] = []
        for n in names.list {
            nameBytes += Array(n.utf8)
            nameFrom.append(Int32(nameBytes.count))
        }

        let counts = RouteGraph.Counts(nodes: nodeCount, edges: count, geometry: geometry.count, cells: cellCount,
                                       cellEdges: cellEdges.count, places: places.count, names: names.list.count, nameBytes: nameBytes.count)
        var head = [RouteGraph.magic, RouteGraph.format] + [nodeCount, count, geometry.count, cellCount, cellEdges.count,
                                                            places.count, names.list.count, nameBytes.count].map { Int32($0) }
        head += [Int32](repeating: 0, count: RouteGraph.headerInts - head.count)

        let new = target.appendingPathExtension("new")
        try? FileManager.default.removeItem(at: new)
        guard FileManager.default.createFile(atPath: new.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        defer { try? FileManager.default.removeItem(at: new) }
        let file = try FileHandle(forWritingTo: new)
        defer { try? file.close() }
        func put<T>(_ list: [T]) throws {
            try list.withUnsafeBytes { bytes in
                // in pieces: one large write would copy all of it
                var at = 0
                while at < bytes.count {
                    let n = min(8 << 20, bytes.count - at)
                    try file.write(contentsOf: Data(bytes[at..<(at + n)]))
                    at += n
                }
            }
        }
        try put(head)
        try put(nodeIds)
        try put(nodes)
        try put(edges)
        try put(geometry)
        try put(from)
        try put(adjacent)
        try put(cells)
        try put(cellEdges)
        try put(spots)
        try put(nameFrom)
        try put(nameBytes)
        (geometry, cellEdges, cells, adjacent, nodes, nodeIds) = ([], [], [], [], [], [])

        // the bends need the roads joined: measured on the finished graph, then written into it
        let graph = RouteGraph([new])
        guard graph.edgeCount == count else { throw CocoaError(.fileReadCorruptFile) }
        let levels = try bends(graph, progress)
        for e in 0..<count {
            var f = edges[e * ints + 3]
            f |= Int32(levels[e] & 3) << RouteGraph.Flags.curvyShift
            if levels[e] & 4 != 0 { f |= RouteGraph.Flags.urban }
            edges[e * ints + 3] = f
        }
        try file.seek(toOffset: UInt64(counts.parts[2]))
        try put(edges)
        try file.synchronize()
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: new, to: target)
        return count
    }

    private func cells(of e: Int, _ nodes: [Int32], _ out: inout [UInt64]) {
        let at = e * RouteGraph.edgeInts, a = Int(edges[at]), b = Int(edges[at + 1]), g = Int(edges[at + 5])
        var la = Double(nodes[a * 2]), lo = Double(nodes[a * 2 + 1]), last: Int32?
        func to(_ qa: Double, _ qo: Double) {
            // long segments are sampled, so that no cell between is missed
            let steps = Int((max(abs(qa - la), abs(qo - lo)) / 1e7 / (RouteGraph.cellDeg / 2)).rounded(.up)) + 1
            for s in 0...steps {
                let t = Double(s) / Double(steps), c = RouteGraph.cell(la + (qa - la) * t, lo + (qo - lo) * t)
                if c != last { out.append(UInt64(UInt32(bitPattern: c)) << 32 | UInt64(e)) }
                last = c
            }
            (la, lo) = (qa, qo)
        }
        if g >= 0 { for i in 0..<Int(geometry[g]) { to(Double(geometry[g + 1 + i * 2]), Double(geometry[g + 2 + i * 2])) } }
        to(Double(nodes[b * 2]), Double(nodes[b * 2 + 1]))
    }

    // MARK: bends

    /// Per edge its level (0...3), +4 in a village.
    private func bends(_ g: RouteGraph, _ progress: (MapImporter.Step, Double) throws -> Void) throws -> [UInt8] {
        var junctions: [Int64: Int] = [:], list: [Int] = []
        for n in 0..<g.nodeCount {
            g.out(n, &list)
            if list.count >= 3 { junctions[RouteGraphBuilder.townCell(g.lat7(n), g.lon7(n)), default: 0] += 1 }
        }
        let towns = Set(junctions.filter { $0.value >= RouteGraphBuilder.townJunctions }.keys)
            .union(streets.filter { $0.value >= RouteGraphBuilder.townStreetKm }.keys)
        let count = g.edgeCount, size = 2048, blocks = (count + size - 1) / size, batch = 64
        var level = [UInt8](repeating: 0, count: count)
        var at = 0
        while at < blocks {
            try progress(.bends, Double(at) / Double(blocks))
            let first = at, n = min(batch, blocks - at)
            level.withUnsafeMutableBufferPointer { out in
                let out = MapImporter.Pointer(out.baseAddress)
                DispatchQueue.concurrentPerform(iterations: n) { i in
                    var list: [Int] = []
                    let from = (first + i) * size
                    for e in from..<min(count, from + size) {
                        var l = UInt8(Curviness.level(RouteGraphBuilder.degreesPerKm(g, e, &list)))
                        if !g.flags(e).isMotorway {
                            let p = g.points(e * 2), m = p[p.count / 2]
                            if towns.contains(RouteGraphBuilder.townCell(Int32((m.latitude * 1e7).rounded()), Int32((m.longitude * 1e7).rounded()))) { l |= 4 }
                        }
                        out.p![e] = l
                    }
                }
            }
            at += n
        }
        try progress(.bends, 1)
        return level
    }

    /// Measured over the edge and half a window of the road going on at both ends: OpenStreetMap cuts roads
    /// into many ways, and a short piece alone says little.
    static func degreesPerKm(_ g: RouteGraph, _ edge: Int, _ list: inout [Int]) -> Double {
        let own = g.points(edge * 2)
        let behind = beyond(g, edge * 2 + 1, &list), ahead = beyond(g, edge * 2, &list)
        let all = behind.reversed() + own + ahead
        let ky = 111_195.0, kx = ky * cos(own[0].latitude * .pi / 180)
        let x = all.map { ($0.longitude - own[0].longitude) * kx }, y = all.map { ($0.latitude - own[0].latitude) * ky }
        return Curviness.between(Curviness.atPoints(x, y), x, y, behind.count, behind.count + own.count - 1)
    }

    /// The points of the road beyond the end of the state, without that end: over the edges of the same name,
    /// the straightest of them, or the only way on.
    static func beyond(_ g: RouteGraph, _ state: Int, _ list: inout [Int]) -> [Coordinate] {
        var out: [Coordinate] = [], s = state, reach = 0.0
        for _ in 0..<40 where reach < Curviness.windowM / 2 {
            guard let next = onward(g, s, &list), next >> 1 != state >> 1 else { break }
            out += g.points(next).dropFirst()
            reach += g.length(next >> 1)
            s = next
        }
        return out
    }

    /// The state in which the road goes on, nil where that is not clear.
    static func onward(_ g: RouteGraph, _ s: Int, _ list: inout [Int]) -> Int? {
        let e = s >> 1, ring = g.flags(e).isRoundabout, name = g.nameNumber(e), course = g.endBearing(s)
        g.out(g.to(s), &list)
        var next: Int?, best = Double.infinity, others = 0, only: Int?
        for x in list where x >> 1 != e {
            others += 1
            guard g.flags(x >> 1).isRoundabout == ring else { continue }
            only = x
            guard name != 0, g.nameNumber(x >> 1) == name else { continue }
            let turn = abs(RouteGraph.turn(course, g.startBearing(x)))
            if turn < best { (best, next) = (turn, x) }
        }
        return next ?? (others == 1 ? only : nil)
    }
}
