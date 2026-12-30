import XCTest
@testable import KawaNavCore

/// Small maps drawn in metres around 46 N / 11 E (x east, y north), written as an OpenStreetMap PBF file and
/// imported like a real one.
struct TestMap {
    static let origin = Coordinate(latitude: 46, longitude: 11)

    static func at(_ x: Double, _ y: Double) -> Coordinate {
        Coordinate(latitude: 46 + y / 111_195, longitude: 11 + x / (111_195 * cos(46 * .pi / 180)))
    }

    private var ids: [String: Int64] = [:]
    private var nodes: [(id: Int64, c: Coordinate, tags: [String: String])] = []
    private var ways: [(refs: [Int64], tags: [String: String])] = []
    private var relations: [(ways: [Int], tags: [String: String])] = []
    /// The last nodes, the ways and the relations in one block, as older files have them.
    var mixed = false

    /// A node; the same place is the same node.
    mutating func node(_ x: Double, _ y: Double, _ tags: [String: String] = [:]) -> Int64 {
        let key = "\(Int(x * 10)),\(Int(y * 10))"
        if let id = ids[key] {
            if !tags.isEmpty { nodes[Int(id) - 1].tags = tags }
            return id
        }
        let id = Int64(nodes.count + 1)
        ids[key] = id
        nodes.append((id, TestMap.at(x, y), tags))
        return id
    }

    mutating func way(_ points: [(Double, Double)], _ highway: String = "secondary", name: String = "", _ tags: [String: String] = [:]) {
        var t = tags
        t["highway"] = highway
        if !name.isEmpty { t["name"] = name }
        ways.append((points.map { node($0.0, $0.1) }, t))
    }

    /// Anything but a road, by its tags alone. Its number, for a relation.
    @discardableResult
    mutating func line(_ points: [(Double, Double)], _ tags: [String: String] = [:]) -> Int {
        ways.append((points.map { node($0.0, $0.1) }, tags))
        return ways.count
    }

    mutating func area(of members: [Int], _ tags: [String: String]) {
        var t = tags
        t["type"] = "multipolygon"
        relations.append((members, t))
    }

    /// Half circles, alternating left and right, eastwards.
    static func snake(_ x0: Double, _ y0: Double, radius: Double, bends: Int) -> [(Double, Double)] {
        var out: [(Double, Double)] = [(x0, y0)]
        for b in 0..<bends {
            let cx = x0 + radius * Double(2 * b + 1)
            for a in stride(from: 174.0, through: 0, by: -6) {
                out.append((cx + radius * cos(a * .pi / 180), y0 + (b % 2 == 0 ? 1 : -1) * radius * sin(a * .pi / 180)))
            }
        }
        out[out.count - 1] = (x0 + 2 * radius * Double(bends), y0)
        return out
    }

    // MARK: the file

    private static func varint(_ v: UInt64) -> [UInt8] {
        var v = v, out: [UInt8] = []
        while v >= 0x80 {
            out.append(UInt8(v & 0x7f) | 0x80)
            v >>= 7
        }
        return out + [UInt8(v)]
    }

    private static func zigzag(_ v: Int64) -> [UInt8] { varint(UInt64(bitPattern: v << 1 ^ v >> 63)) }
    private static func field(_ n: Int, _ b: [UInt8]) -> [UInt8] { varint(UInt64(n << 3 | 2)) + varint(UInt64(b.count)) + b }

    private static func blob(_ type: String, _ body: [UInt8]) -> [UInt8] {
        let blob = field(1, body) // not packed
        let head = field(1, Array(type.utf8)) + varint(3 << 3) + varint(UInt64(blob.count))
        return [0, 0, UInt8(head.count >> 8), UInt8(head.count & 0xFF)] + head + blob
    }

    func pbf() -> Data {
        var strings = [""], numbers: [String: Int] = [:]
        func number(_ s: String) -> UInt64 {
            if let n = numbers[s] { return UInt64(n) }
            numbers[s] = strings.count
            strings.append(s)
            return UInt64(strings.count - 1)
        }
        func block(_ groups: [UInt8]...) -> [UInt8] {
            TestMap.blob("OSMData", TestMap.field(1, strings.flatMap { TestMap.field(1, Array($0.utf8)) }) + groups.flatMap { TestMap.field(2, $0) })
        }
        var id: [UInt8] = [], la: [UInt8] = [], lo: [UInt8] = [], kv: [UInt8] = [], last: (Int64, Int64, Int64) = (0, 0, 0)
        for n in nodes {
            let v = (n.id, Int64((n.c.latitude * 1e7).rounded()), Int64((n.c.longitude * 1e7).rounded()))
            id += TestMap.zigzag(v.0 - last.0)
            la += TestMap.zigzag(v.1 - last.1)
            lo += TestMap.zigzag(v.2 - last.2)
            last = v
            for (k, t) in n.tags { kv += TestMap.varint(number(k)) + TestMap.varint(number(t)) }
            kv.append(0)
        }
        let dense = TestMap.field(2, TestMap.field(1, id) + TestMap.field(8, la) + TestMap.field(9, lo) + TestMap.field(10, kv))
        let points = block(dense)
        var group: [UInt8] = []
        for (i, w) in ways.enumerated() {
            var before: Int64 = 0, refs: [UInt8] = []
            for r in w.refs {
                refs += TestMap.zigzag(r - before)
                before = r
            }
            let tags = Array(w.tags)
            group += TestMap.field(3, TestMap.varint(1 << 3) + TestMap.varint(UInt64(i + 1))
                + TestMap.field(2, tags.flatMap { TestMap.varint(number($0.key)) }) + TestMap.field(3, tags.flatMap { TestMap.varint(number($0.value)) })
                + TestMap.field(8, refs))
        }
        var areas: [UInt8] = []
        for (i, r) in relations.enumerated() {
            var before: Int64 = 0, ids: [UInt8] = []
            for w in r.ways {
                ids += TestMap.zigzag(Int64(w) - before)
                before = Int64(w)
            }
            let tags = Array(r.tags)
            areas += TestMap.field(4, TestMap.varint(1 << 3) + TestMap.varint(UInt64(i + 1))
                + TestMap.field(2, tags.flatMap { TestMap.varint(number($0.key)) }) + TestMap.field(3, tags.flatMap { TestMap.varint(number($0.value)) })
                + TestMap.field(9, ids) + TestMap.field(10, r.ways.flatMap { _ in TestMap.varint(1) }))
        }
        let head = TestMap.blob("OSMHeader", TestMap.field(5, Array("Sort.Type_then_ID".utf8)))
        return Data(head + (mixed ? block(dense, group, areas) : points + block(group) + block(areas)))
    }

    func file() throws -> URL {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try pbf().write(to: base)
        defer { try? FileManager.default.removeItem(at: base) }
        let out = base.appendingPathExtension("graph")
        try MapImporter(base).run(to: out)
        return out
    }

    /// The graph and what else the map shows and knows.
    func sheet() throws -> (graph: RouteGraph, sheet: MapSheet) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let roads = base.appendingPathExtension("graph"), out = base.appendingPathExtension("sheet")
        try pbf().write(to: base)
        defer { for f in [base, roads, out] { try? FileManager.default.removeItem(at: f) } }
        let importer = MapImporter(base)
        try importer.run(to: roads)
        try importer.writeSheet(roads: roads, to: out)
        return (RouteGraph([roads]), try XCTUnwrap(MapSheet(out)))
    }

    func graph() throws -> RouteGraph {
        let url = try file()
        defer { try? FileManager.default.removeItem(at: url) }
        return RouteGraph([url])
    }
}

final class OfflineMapTests: XCTestCase {

    /// A straight road and a winding one from the same west to the same east.
    private func twoRoads(_ highway: String = "secondary", _ tags: [String: String] = [:]) throws -> RouteGraph {
        var m = TestMap()
        m.way([(0, 0), (1000, 0), (2000, 0), (3000, 0), (4000, 0), (5000, 0)], highway, name: "Straight", tags)
        m.way(TestMap.snake(0, 0, radius: 5000.0 / 44, bends: 22), "tertiary", name: "Snake")
        m.way([(-500, 0), (0, 0)], name: "West")
        m.way([(5000, 0), (5500, 0)], name: "East")
        return try m.graph()
    }

    private func names(_ g: RouteGraph, _ r: OfflineRoute) -> Set<String> { Set(r.states.map { g.name($0 >> 1).name }) }

    private func route(_ g: RouteGraph, _ p: RouteProfile, _ points: (Double, Double)...) throws -> OfflineRoute {
        try Router(g).route(.init(points: points.map { TestMap.at($0.0, $0.1) }, profile: p))
    }

    func testFastestTakesTheStraightRoadAndCurvyTheBends() throws {
        let g = try twoRoads()
        let fast = try route(g, .init(.fastest), (-400, 20), (5400, 20))
        XCTAssertTrue(names(g, fast).contains("Straight"))
        XCTAssertEqual(fast.length, 5800, accuracy: 20)
        XCTAssertEqual(Ruler(fast.path).length, fast.length, accuracy: 20)
        XCTAssertLessThan(Geo.distance(fast.path[0], TestMap.at(-400, 0)), 1)
        XCTAssertLessThan(Geo.distance(fast.path[fast.path.count - 1], TestMap.at(5400, 0)), 1)
        let curvy = try route(g, .init(.extraCurvy), (-400, 20), (5400, 20))
        XCTAssertTrue(names(g, curvy).contains("Snake"))
        XCTAssertEqual(curvy.length, 8650, accuracy: 150)
        XCTAssertGreaterThan(curvy.windingShare, 0.8)
    }

    func testMotorwaysOnewaysAndGravel() throws {
        var g = try twoRoads("motorway")
        XCTAssertTrue(names(g, try route(g, .init(.fastest), (-400, 0), (5400, 0))).contains("Straight"))
        XCTAssertTrue(names(g, try route(g, .init(.fastest, avoidMotorways: true), (-400, 0), (5400, 0))).contains("Snake"))
        XCTAssertTrue(names(g, try route(g, .init(.fastest), (5400, 0), (-400, 0))).contains("Snake"), "a motorway is a oneway")
        g = try twoRoads("secondary", ["surface": "gravel"])
        XCTAssertTrue(names(g, try route(g, .init(.fastest), (-400, 0), (5400, 0))).contains("Snake"))
        g = try twoRoads("secondary", ["access": "private"])
        XCTAssertTrue(names(g, try route(g, .init(.fastest), (-400, 0), (5400, 0))).contains("Snake"))
    }

    func testOnTheSameRoadAndWithACourse() throws {
        var m = TestMap()
        m.way([(0, 0), (1000, 0)], name: "South")
        m.way([(1000, 0), (1000, 1000)], name: "East")
        m.way([(1000, 1000), (0, 1000)], name: "North")
        m.way([(0, 1000), (0, 0)], name: "West")
        let g = try m.graph()
        XCTAssertEqual(try route(g, .init(.fastest), (500, 5), (400, 5)).length, 100, accuracy: 2)
        var r = Router.Request(points: [TestMap.at(500, 0), TestMap.at(400, 0)], profile: .init(.fastest))
        r.startCourse = 90
        XCTAssertEqual(try Router(g).route(r).length, 3900, accuracy: 15, "round the block, not on the spot")
    }

    func testNoRoadAndNoConnection() throws {
        var m = TestMap()
        m.way([(0, 0), (1000, 0)])
        m.way([(0, 3000), (1000, 3000)])
        let g = try m.graph()
        XCTAssertThrowsError(try route(g, .init(.fastest), (0, 0), (500, 3000))) { XCTAssertEqual($0 as? Router.Failure, .noConnection) }
        XCTAssertThrowsError(try route(g, .init(.fastest), (0, 0), (20_000, 20_000))) { XCTAssertEqual($0 as? Router.Failure, .noRoad(1)) }
    }

    func testRegionsAreJoinedAtSharedJunctions() throws {
        // one map cut in two by leaving a way out of each: the ids of the shared points are the same
        var a = TestMap(), b = TestMap()
        for i in 0..<2 {
            var m = TestMap()
            _ = [m.node(0, 0), m.node(1000, 0), m.node(2000, 0)]
            m.way(i == 0 ? [(0, 0), (1000, 0)] : [(1000, 0), (2000, 0)], name: i == 0 ? "A" : "B")
            if i == 0 { a = m } else { b = m }
        }
        let files = [try a.file(), try b.file()]
        defer { files.forEach { try? FileManager.default.removeItem(at: $0) } }
        let g = RouteGraph(files)
        let r = try route(g, .init(.fastest), (100, 0), (1900, 0))
        XCTAssertEqual(r.length, 1800, accuracy: 5)
        XCTAssertEqual(names(g, r), ["A", "B"])
    }

    // MARK: maneuvers

    private func steps(_ g: RouteGraph, _ points: (Double, Double)..., left: Bool = false) throws -> [Instructions.Step] {
        let r = try Router(g).route(.init(points: points.map { TestMap.at($0.0, $0.1) }, profile: .init(.fastest)))
        return Instructions.steps(g, r, leftHandTraffic: left)
    }

    func testTurnsOnlyWhereThereIsAChoice() throws {
        var m = TestMap()
        m.way([(0, 0), (500, 0), (1000, 0)], name: "Main")
        m.way([(500, 0), (500, 500)], name: "Side", ["ref": "B 11"])
        m.way([(500, 500), (900, 500)], name: "Bend") // the only way on
        let g = try m.graph()
        XCTAssertEqual(try steps(g, (10, 0), (900, 0)), [])
        let turn = try steps(g, (10, 0), (800, 500))
        XCTAssertEqual(turn.map(\.turn), [1])
        XCTAssertEqual(turn[0].road, "B 11 Side")
        XCTAssertEqual(try steps(g, (800, 500), (10, 0)).map(\.turn), [2])
    }

    /// The same junctions as in `InstructionsTest.java`.
    private func bend(_ degrees: Double, _ after: String, _ ref: String, other: Double, _ highway: String) throws -> [Int] {
        let a = degrees * .pi / 180, b = other * .pi / 180
        var m = TestMap()
        m.way([(0, 0), (1000, 0)], "primary", name: "Main", ["ref": "B 11"])
        m.way([(1000, 0), ((1000 + 900 * cos(a)).rounded(), (900 * sin(a)).rounded())], "primary", name: after, ["ref": ref])
        m.way([(1000, 0), ((1000 + 900 * cos(b)).rounded(), (900 * sin(b)).rounded())], highway, name: "Side")
        return try steps(try m.graph(), (100, 0), (1000 + 800 * cos(a), 800 * sin(a))).map(\.turn)
    }

    func testNothingIsSaidOnTheRoadRiddenOn() throws {
        XCTAssertEqual(try bend(5, "Main", "B 11", other: -25, "residential"), [])
        XCTAssertEqual(try bend(20, "High Street", "B 11", other: -60, "secondary"), [])
        XCTAssertEqual(try bend(80, "Main", "B 11", other: -90, "residential"), [])
        XCTAssertEqual(try bend(20, "Main", "B 11", other: -20, "primary"), [9])
        XCTAssertEqual(try bend(80, "Main", "B 11", other: 0, "residential"), [1])
        XCTAssertEqual(try bend(80, "High Street", "B 2", other: -90, "residential"), [1])
    }

    func testATurningLaneIsTheTurn() throws {
        var m = TestMap()
        m.way([(0, 0), (940, 0), (1000, 0), (2000, 0)], "primary", name: "Main")
        m.way([(940, 0), (1000, -60)], "primary_link", ["oneway": "yes"])
        m.way([(1000, 0), (1000, -60), (1000, -1000)], "secondary", name: "South")
        let s = try steps(try m.graph(), (100, 0), (1000, -900))
        XCTAssertEqual(s.map(\.turn), [2])
        XCTAssertEqual(s.first?.road, "South")
    }

    func testRoundaboutCountsTheExits() throws {
        var m = TestMap()
        let ring = (0...12).map { i -> (Double, Double) in
            let a = Double(i % 12) * .pi / 6
            return ((30 * sin(a)).rounded(), (30 * -cos(a)).rounded()) // anticlockwise from the south
        }
        m.way(ring, "secondary", ["junction": "roundabout"])
        m.way([(0, -500), (0, -30)], name: "South")
        m.way([(30, 0), (500, 0)], name: "East")
        m.way([(0, 30), (0, 500)], name: "North")
        m.way([(-30, 0), (-500, 0)], name: "West")
        let g = try m.graph()
        XCTAssertEqual(try steps(g, (0, -400), (400, 0)).map(\.turn), [30])
        let north = try steps(g, (0, -400), (0, 400))
        XCTAssertEqual(north.map(\.turn), [31])
        XCTAssertEqual(north[0].road, "North")
        XCTAssertEqual(try steps(g, (0, -400), (-400, 0)).map(\.exit), [3])
    }

    func testAnswersLikeADirectionsService() throws {
        var m = TestMap()
        m.way([(0, 0), (500, 0), (1000, 0)], name: "Main")
        m.way([(500, 0), (500, 500), (520, 900)], name: "Side")
        let d = OfflineDirections(try m.graph()) { "\($0.kind) \($0.road)" }
        XCTAssertTrue(d.covers(TestMap.at(300, 50)))
        XCTAssertFalse(d.covers(TestMap.at(300, -5000)))
        let a = try d.route(.init(points: [TestMap.at(10, 0), TestMap.at(520, 900)], profile: .init(.fastest)), arrival: "there")
        let guide = RouteGuide(steps: a.steps)
        XCTAssertEqual(guide.maneuvers.map(\.turn), [1, KawaProtocol.turnDestination])
        XCTAssertEqual(guide.maneuvers[0].at, 490, accuracy: 2)
        XCTAssertEqual(guide.maneuvers[0].instruction, "turn Side")
        // and an imported line gets its turns from it
        var line = LineRoute(line: guide.path)
        while let leg = line.open.first {
            let (from, to) = line.ends(of: leg)
            let piece = try d.route(.init(points: [from, to], profile: .init(.fastest)))
            line.apply(piece.steps, seconds: piece.seconds)
        }
        XCTAssertEqual(line.maneuvers.map(\.instruction), ["turn Side"])
    }

    // MARK: round trips

    func testRoundTripOnAGridOfRoads() throws {
        var m = TestMap()
        for i in 0...10 {
            let line = (0...10).map { Double($0) * 2000 }
            m.way(line.map { ($0, Double(i) * 2000) }, name: "Row \(i)")
            m.way(line.map { (Double(i) * 2000, $0) }, name: "Column \(i)")
        }
        let d = OfflineDirections(try m.graph()) { "\($0.kind)" }
        for roads in RoundTrip.Roads.allCases {
            var r = RoundTrip.Request(start: TestMap.at(10_000, 10_000), lengthM: 30_000)
            r.roads = roads
            let line = try XCTUnwrap(try d.trip(r))
            XCTAssertEqual(line.length, 30_000, accuracy: 6000)
            XCTAssertLessThan(Geo.distance(line.path[0], line.path[line.path.count - 1]), 5)
            XCTAssertEqual(line.spurs().count, 0)
        }
    }

    func testTripsThroughPlacesOnAGridOfRoads() throws {
        var m = TestMap()
        for i in 0...20 {
            let line = (0...20).map { Double($0) * 2000 }
            m.way(line.map { ($0, Double(i) * 2000) }, name: "Row \(i)")
            m.way(line.map { (Double(i) * 2000, $0) }, name: "Column \(i)")
        }
        m.way([(26_000, 26_000), (26_700, 26_700)], name: "Dead end")
        let d = OfflineDirections(try m.graph()) { "\($0.kind)" }
        let places = [TestMap.at(26_700, 26_700), TestMap.at(14_000, 25_000)]
        for roads in RoundTrip.Roads.allCases {
            for (end, extra, wish) in [(nil, nil, 80_000), (TestMap.at(36_000, 20_000), 20_000, nil), (TestMap.at(36_000, 20_000), nil, nil)] as [(Coordinate?, Double?, Double?)] {
                var r = RoundTrip.Request(start: TestMap.at(20_000, 20_000), lengthM: wish ?? 0)
                (r.roads, r.end, r.extraM, r.vias) = (roads, end, extra, places)
                let line = try XCTUnwrap(try d.trip(r)), ruler = Ruler(line.path)
                for p in places { XCTAssertLessThan(ruler.nearest(p, from: 0).off, 30, "\(roads)") }
                XCTAssertLessThan(Geo.distance(line.path[line.path.count - 1], end ?? r.start), 5)
                if let wish { XCTAssertEqual(line.length, wish, accuracy: wish * 0.15, "\(roads)") }
                if let extra {
                    var direct = r
                    (direct.extraM, direct.roads) = (nil, .quick)
                    let short = try XCTUnwrap(try d.trip(direct))
                    XCTAssertEqual(line.length, short.length + extra, accuracy: 5000, "\(roads)")
                }
            }
        }
        var off = RoundTrip.Request(start: TestMap.at(20_000, 20_000), lengthM: 80_000)
        off.vias = [TestMap.at(20_000, -30_000)]
        XCTAssertNil(try d.trip(off))
    }

    func testCobblestonesAreRiddenRoundWhenAsked() throws {
        var m = TestMap()
        m.way([(0, 0), (1000, 0)], name: "Before")
        m.way([(1000, 0), (2000, 0)], name: "Old town", ["surface": "sett"])
        m.way([(2000, 0), (3000, 0)], name: "After")
        m.way([(1000, 0), (1000, 800), (2000, 800), (2000, 0)], name: "Round it")
        // the only way to here has them
        m.way([(3000, 0), (3500, 0)], name: "Alley", ["surface": "cobblestone"])
        let router = Router(try m.graph())
        for kind in RouteProfile.Kind.allCases {
            let r = { (avoid: Bool, to: Double) in
                try router.route(.init(points: [TestMap.at(10, 0), TestMap.at(to, 0)], profile: .init(kind, avoidRough: avoid))).length
            }
            XCTAssertEqual(try r(true, 2900), 4490, accuracy: 20)
            XCTAssertEqual(try r(true, 3400), 4990, accuracy: 20)
        }
        let plain = try router.route(.init(points: [TestMap.at(10, 0), TestMap.at(2900, 0)], profile: .init(.fastest)))
        XCTAssertEqual(plain.length, 2890, accuracy: 20)
    }

    func testBumpsAndSlabsAreRiddenRoundWhenAsked() throws {
        for what in ["bump", "slabs"] {
            var m = TestMap()
            if what == "bump" { _ = m.node(1500, 0, ["traffic_calming": "hump"]) }
            m.way([(0, 0), (1000, 0)])
            m.way([(1000, 0), (1500, 0), (2000, 0)], name: "Short", what == "slabs" ? ["surface": "concrete:plates"] : [:])
            m.way([(1000, 0), (1000, 150), (2000, 150), (2000, 0)], name: "Round it")
            m.way([(2000, 0), (3000, 0)])
            let router = Router(try m.graph())
            for (on, metres) in [(false, 2890.0), (true, 3190)] {
                let r = try router.route(.init(points: [TestMap.at(10, 0), TestMap.at(2900, 0)], profile: .init(.fastest, avoidRough: on, avoidObstacles: on)))
                XCTAssertEqual(r.length, metres, accuracy: 20, what)
            }
        }
    }

    func testABumpInASideStreetIsNotOnTheWay() throws {
        var m = TestMap()
        _ = m.node(1000, 6, ["traffic_calming": "hump"]) // in the side street, close to the junction
        _ = m.node(2000, 0, ["traffic_calming": "hump"])
        m.way([(0, 0), (1000, 0), (2000, 0), (3000, 0)], name: "Main")
        m.way([(1000, 0), (1000, 6), (1000, 500)], name: "Side")
        let g = try m.graph()
        XCTAssertEqual(RoadReport([TestMap.at(0, 0), TestMap.at(3000, 0)], graph: g).spots.map { $0.from.rounded() }, [2000])
        // a line from elsewhere, drawn 5 m beside the road
        XCTAssertEqual(RoadReport([TestMap.at(0, -5), TestMap.at(3000, -5)], graph: g).spots.map { $0.from.rounded() }, [2000])
    }

    // MARK: what waits on the road

    func testHazardsLimitsAndFuelOnTheLine() throws {
        var m = TestMap()
        _ = m.node(1000, 0, ["railway": "level_crossing"])
        _ = m.node(2000, 0, ["traffic_calming": "hump"])
        _ = m.node(2100, 0, ["traffic_calming": "hump"])
        _ = m.node(4000, 5, ["traffic_sign": "DE:142-10"])
        _ = m.node(3000, 150, ["amenity": "fuel", "brand": "Tankwart"])
        _ = m.node(3000, 900, ["amenity": "fuel", "brand": "Too far"])
        _ = m.node(1500, 200, ["railway": "level_crossing"]) // on another road
        _ = m.node(500, 0, ["highway": "speed_camera"])
        m.way([(0, 0), (1000, 0), (2000, 0), (2100, 0), (5000, 0)], name: "Main", ["maxspeed": "100"])
        m.way([(5000, 0), (5500, 0)], name: "Track", ["surface": "gravel", "maxspeed": "30"])
        m.way([(5500, 0), (7000, 0)], name: "Main")
        let g = try m.graph()
        let report = RoadReport([TestMap.at(0, 0), TestMap.at(5000, 0), TestMap.at(7000, 0)], graph: g)
        XCTAssertEqual(report.known, 1, accuracy: 0.02)
        XCTAssertEqual(report.spots.map(\.kind), [.levelCrossing, .bump, .animals, .unpaved])
        XCTAssertEqual(report.spots[0].from, 1000, accuracy: 3)
        XCTAssertEqual(report.spots[1].length, 100, accuracy: 3)
        XCTAssertEqual(report.unpaved[0].length, 500, accuracy: 45)
        XCTAssertEqual(report.limit(at: 3000), 100)
        XCTAssertEqual(report.limit(at: 5300), 30)
        XCTAssertNil(report.limit(at: 6500))
        XCTAssertEqual(report.fuel.map(\.name), ["Tankwart"])
        XCTAssertEqual(g.limit(at: TestMap.at(700, 4), course: 270), 100)
        XCTAssertEqual(g.fuel(near: TestMap.at(3000, 0), within: 2000).map(\.name), ["Tankwart", "Too far"])
    }

    func testFuelStop() throws {
        var m = TestMap()
        for km in [20.0, 60, 95, 140] { _ = m.node(km * 1000, 50, ["amenity": "fuel", "name": "\(Int(km))"]) }
        m.way((0...160).map { (Double($0) * 1000, 0) })
        let path = [TestMap.at(0, 0), TestMap.at(160_000, 0)]
        // a straight line in degrees, as the road is
        let r = RoadReport(path, graph: try m.graph())
        XCTAssertEqual(r.fuel.count, 4)
        XCTAssertNil(r.fuelStop(from: 0, range: 200_000, length: 160_000))
        XCTAssertEqual(r.fuelStop(from: 0, range: 130_000, length: 160_000)?.stop?.name, "95")
        let none = try XCTUnwrap(r.fuelStop(from: 0, range: 45_000, length: 160_000))
        XCTAssertTrue(none.missing)
    }

    func testTheRoadAheadWithoutARoute() throws {
        var m = TestMap()
        m.way([(0, 0), (400, 0), (800, 0)], name: "Main")
        m.way([(800, 0), (800, 400)], name: "Main") // the road turns off, the side road goes on
        m.way([(800, 0), (1200, 0)], "residential", name: "Side")
        m.way([(400, 0), (400, -400)], "residential", name: "Lane")
        let g = try m.graph()
        let on = g.ahead(of: TestMap.at(100, 3), course: 92)
        XCTAssertEqual(Ruler(on).length, 700, accuracy: 5, "to where it is not clear how it goes on")
        XCTAssertEqual(Ruler(g.ahead(of: TestMap.at(100, 3), course: 268)).length, 100, accuracy: 3)
        XCTAssertTrue(g.ahead(of: TestMap.at(100, 300), course: 92).isEmpty)
    }

    // MARK: broken files

    func testABrokenFileIsAnError() throws {
        var m = TestMap()
        m.way([(0, 0), (1000, 0)])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), whole = m.pbf()
        defer { try? FileManager.default.removeItem(at: url) }
        for data in [Data("<html>".utf8), Data(), whole.prefix(whole.count - 20)] {
            try data.write(to: url)
            XCTAssertThrowsError(try MapImporter(url).run(to: url.appendingPathExtension("graph")))
        }
        try whole.write(to: url)
        XCTAssertThrowsError(try MapImporter(url, cancelled: { true }).run(to: url.appendingPathExtension("graph"))) { XCTAssertTrue($0 is MapImporter.Cancelled) }
        XCTAssertFalse(RouteGraph.isGraph(url))
    }

    func testRegionList() throws {
        let json = """
        [{"id":"germany","name":"Germany","parent":"europe","country":"DE","pbf":"https://x.de/germany.osm.pbf","megabytes":4909,"rings":[[5,47,15,47,15,55,5,55,5,47]]},
        {"id":"brandenburg","name":"Brandenburg (mit Berlin)","parent":"germany","pbf":"https://x.de/brandenburg.osm.pbf","rings":[[11,51,15,51,15,54,11,54,11,51]]}]
        """
        let list = MapRegion.list(Data(json.utf8))
        XCTAssertEqual(list.map(\.id), ["brandenburg", "germany"])
        XCTAssertEqual(list[0].parent, "Germany")
        XCTAssertEqual(list[1].megabytes, 4909)
        XCTAssertEqual(MapRegion.around(.init(latitude: 52.75, longitude: 13.2), list)?.id, "brandenburg")
        XCTAssertEqual(MapRegion.around(.init(latitude: 48, longitude: 11.5), list)?.id, "germany")
        XCTAssertNil(MapRegion.around(.init(latitude: 40, longitude: 0), list))
        XCTAssertEqual(MapRegion.list(Data("<html>".utf8)), [])
    }

    /// The list the app comes with.
    func testTheAppsRegions() throws {
        let file = URL(fileURLWithPath: #filePath).appendingPathComponent("../../../../KawaNav/Resources/MapRegions.json").standardized
        let c = MapCatalog(MapRegion.list(try Data(contentsOf: file)))
        XCTAssertGreaterThan(c.all.count, 500)
        XCTAssertEqual(c.parts("germany").count, 16)
        let germany = c.toLoad("germany")
        XCTAssertEqual(germany.count, 27)
        XCTAssertFalse(germany.contains("berlin")) // in Brandenburg's
        XCTAssertFalse(germany.contains("bremen")) // in Niedersachsen's
        XCTAssertEqual(c.toLoad("bayern").count, 7)
        XCTAssertEqual(c.around(.init(latitude: 47.656, longitude: 11.365))?.id, "oberbayern")
        XCTAssertEqual(c.around(.init(latitude: 47.27, longitude: 11.39))?.id, "austria")
        XCTAssertEqual(c.country(of: "oberbayern")?.country, "DE")
        XCTAssertTrue(c.all.allSatisfy { $0.megabytes != nil && !$0.name.contains("<") })
    }

    private func region(_ id: String, _ parent: String?, _ country: String? = nil, _ box: (Double, Double, Double, Double), _ megabytes: Int? = nil) -> [String: Any] {
        let (w, s, e, n) = box
        var r: [String: Any] = ["id": id, "name": id, "pbf": "https://x.de/\(id).osm.pbf", "rings": [[w, s, e, s, e, n, w, n, w, s]]]
        r["parent"] = parent
        r["country"] = country
        r["megabytes"] = megabytes
        return r
    }

    func testCatalog() throws {
        let features = [
            region("europe", nil, nil, (-10, 35, 30, 70)),
            region("germany", "europe", "DE", (5, 47, 15, 55)),
            region("bayern", "germany", nil, (9, 47, 14, 50)),
            region("oberbayern", "bayern", nil, (10, 47, 13, 49), 262),
            region("schwaben", "bayern", nil, (9, 47, 10, 49), 128),
            region("brandenburg", "germany", nil, (11, 51, 15, 54), 298),
            region("berlin", "germany", nil, (13, 52, 13.8, 52.7), 100),
            region("dach", "europe", nil, (5, 45, 17, 55)),
            region("austria", "europe", "AT", (9, 46, 17, 49), 818),
            region("huge", "europe", "XX", (20, 60, 25, 65), 5000),
        ]
        let c = MapCatalog(MapRegion.list(try JSONSerialization.data(withJSONObject: features)))
        XCTAssertEqual(c.continents.map(\.id), ["europe"])
        XCTAssertEqual(c.parts("europe").map(\.id), ["austria", "germany", "huge"])
        // a state is its districts, and Berlin is in Brandenburg's file
        XCTAssertEqual(c.toLoad("bayern"), ["oberbayern", "schwaben"])
        XCTAssertEqual(c.toLoad("germany"), ["oberbayern", "schwaben", "brandenburg"])
        XCTAssertEqual(c.toLoad("berlin"), ["berlin"])
        XCTAssertEqual(c.toLoad("austria"), ["austria"])
        XCTAssertEqual(c.toLoad("huge"), [])
        XCTAssertEqual(c.megabytes(c.toLoad("germany") + ["schwaben"]), 688)
        XCTAssertEqual(c["germany"]?.country, "DE")
        XCTAssertEqual(c.country(of: "oberbayern")?.id, "germany")
        XCTAssertEqual(c.country(of: "austria")?.id, "austria")
        XCTAssertTrue(c.isLoaded("oberbayern", ["bayern"]))
        XCTAssertFalse(c.isLoaded("bayern", ["oberbayern"]))
        XCTAssertEqual(c.around(.init(latitude: 48, longitude: 11.5))?.id, "oberbayern")
        XCTAssertTrue(MapCatalog().isEmpty)
    }
}

final class RoadAlertsTests: XCTestCase {
    private func line(_ points: [(Double, Double)]) -> [Coordinate] { points.map { TestMap.at($0.0, $0.1) } }

    /// 1 km straight, a hairpin to the left of 15 m radius, back.
    private var hairpin: [Coordinate] {
        var p: [(Double, Double)] = [(0, 0), (1000, 0)]
        for a in stride(from: -80.0, through: 90, by: 10) {
            let r = a * Double.pi / 180
            p.append((1000 + 15 * cos(r), 15 + 15 * sin(r)))
        }
        p.append((0, 30))
        return line(p)
    }

    func testBendsOfALine() throws {
        let bends = RoadReport(hairpin).bends
        XCTAssertEqual(bends.count, 1)
        XCTAssertEqual(bends[0].turn, 7)
        XCTAssertEqual(bends[0].severity, 3)
        XCTAssertFalse(bends[0].isRight)
        XCTAssertEqual(bends[0].from, 1000, accuracy: 15)
        XCTAssertTrue(RoadReport(hairpin, turns: [1010]).bends.isEmpty, "a maneuver there says it already")
        XCTAssertTrue(RoadReport(line([(0, 0), (3000, 10)])).bends.isEmpty)
    }

    func testAHairpinIsSaidOnceAndEarlierWhenTooFast() throws {
        let r = RoadReport(hairpin)
        func first(_ speed: Double, _ level: RoadAlerts.Bends) -> (Double, Bool)? {
            var a = RoadAlerts(), hits: [(Double, Bool)] = []
            for s in stride(from: 0.0, to: 1000, by: speed) {
                if let n = a.say(r, at: s, speed: speed, bends: level, now: s / speed), case .bend(_, let fast) = n.what { hits.append((n.distance, fast)) }
            }
            XCTAssertLessThanOrEqual(hits.count, 1)
            return hits.first
        }
        let slow = try XCTUnwrap(first(8, .hairpins)), quick = try XCTUnwrap(first(28, .hairpins))
        XCTAssertFalse(slow.1)
        XCTAssertEqual(slow.0, 50, accuracy: 9)
        XCTAssertTrue(quick.1)
        XCTAssertGreaterThan(quick.0, 150)
        XCTAssertNil(first(28, .off).map { $0.0 })
    }

    func testWhatWasSaidStaysSaidOnANewLine() {
        let r = RoadReport(hairpin), later = RoadReport(Array(line([(500, 0)]) + hairpin.dropFirst()))
        var a = RoadAlerts()
        XCTAssertNotNil(a.say(r, at: 960, speed: 10, bends: .all, now: 0))
        a.move(from: r, to: later)
        XCTAssertNil(a.say(later, at: 460, speed: 10, bends: .all, now: 10))
    }

    func testTheManeuverComesFirst() {
        let r = RoadReport(hairpin)
        var a = RoadAlerts()
        XCTAssertNil(a.say(r, at: 960, speed: 10, turnAt: 1000, bends: .all, now: 0))
        XCTAssertNil(RoadAlerts.show(r, at: 900, speed: 10, turnAt: 1020))
        XCTAssertNotNil(RoadAlerts.show(r, at: 900, speed: 10))
    }

    func testDashShowsABendOnlyWellBeforeTheManeuver() {
        func turn(_ bend: Double, _ nav: Double?) -> Int? {
            DashArbiter.decide(.init(nav: nav.map { .init(turn: 1, distanceM: $0) }, bend: (8, bend)))?.turn
        }
        XCTAssertEqual(turn(200, 900), 8)
        XCTAssertEqual(turn(400, 900), 1)
        XCTAssertEqual(turn(200, 230), 1)
        XCTAssertEqual(turn(400, nil), 8)
    }
}
