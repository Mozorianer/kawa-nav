import XCTest
@testable import KawaNavCore

final class MapSheetTests: XCTestCase {

    private func town() -> TestMap {
        var m = TestMap()
        _ = m.node(0, 0, ["place": "town", "name": "Bad Tölz"])
        _ = m.node(12_000, 0, ["place": "village", "name": "Kochel am See"])
        _ = m.node(12_100, 50, ["amenity": "fuel", "brand": "Aral"])
        _ = m.node(300, 100, ["amenity": "fuel"])
        _ = m.node(400, 200, ["amenity": "restaurant", "name": "Gasthof Alte Straße"])
        _ = m.node(15_000, 3000, ["mountain_pass": "yes", "name": "Kesselberg", "ele": "858"])
        m.way([(-500, 0), (0, 0), (500, 0)], "residential", name: "Hauptstraße")
        m.way([(11_500, 0), (12_000, 0), (12_500, 0)], "residential", name: "Hauptstraße")
        m.way([(500, 0), (6000, 0), (11_500, 0)], "secondary", ["ref": "St 2072", "maxspeed": "100"])
        return m
    }

    private func names(_ text: String, near: Coordinate? = nil, _ s: MapSheet) -> [String] {
        MapSearch.find(text, near: near, in: [s]).map { $0.detail.isEmpty ? $0.name : "\($0.name), \($0.detail)" }
    }

    func testFindsPlacesHoweverTheyAreTyped() throws {
        let s = try town().sheet().sheet
        for text in ["Bad Tölz", "bad tolz", "Bad Toelz", "bad tö", "TÖLZ"] { XCTAssertEqual(names(text, s).first, "Bad Tölz", text) }
        XCTAssertEqual(names("kesselberg", s), ["Kesselberg, 858 m"])
        XCTAssertEqual(names("gasthof", s), ["Gasthof Alte Straße, Bad Tölz"])
        XCTAssertEqual(names("Aral", s), ["Aral, Kochel am See"])
        XCTAssertEqual(names("Paris", s), [])
        XCTAssertEqual(names("", s), [])
        XCTAssertEqual(names("x", s), [])
    }

    func testStreetsBelongToTheirTownAndNearOnesComeFirst() throws {
        let s = try town().sheet().sheet
        XCTAssertEqual(names("hauptstr kochel", s), ["Hauptstraße, Kochel am See"])
        XCTAssertEqual(names("Hauptstraße 12, 83646 Bad Tölz", s), ["Hauptstraße, Bad Tölz"], "house number and postcode are passed over")
        XCTAssertEqual(names("Hauptstrasse", near: TestMap.at(11_000, 0), s), ["Hauptstraße, Kochel am See", "Hauptstraße, Bad Tölz"])
        XCTAssertEqual(names("Hauptstrasse", near: TestMap.at(100, 0), s).first, "Hauptstraße, Bad Tölz")
    }

    func testWhatIsAround() throws {
        let s = try town().sheet().sheet
        let fuel = MapSearch.around(TestMap.at(0, 0), [.fuel], within: 20_000, in: [s, s])
        XCTAssertEqual(fuel.map(\.place.name), ["", "Aral"], "each once, though two maps hold it")
        XCTAssertEqual(fuel[0].metres, 316, accuracy: 3)
        XCTAssertEqual(MapSearch.around(TestMap.at(0, 0), [.fuel], within: 1000, in: [s]).count, 1)
    }

    func testAreasOfSeveralWaysAndHoles() throws {
        for mixed in [false, true] {
            var m = town()
            m.mixed = mixed
            // a lake whose shore is two ways, with an island
            let west = m.line([(2000, 2000), (1000, 2000), (1000, 4000), (2000, 4000)])
            let east = m.line([(2000, 2000), (3000, 2000), (3000, 4000), (2000, 4000)])
            let island = m.line([(1800, 2900), (2200, 2900), (2200, 3100), (1800, 3100), (1800, 2900)])
            m.area(of: [west, east, island], ["natural": "water"])
            m.line([(4000, 2000), (5000, 2000), (5000, 3000), (4000, 3000), (4000, 2000)], ["landuse": "forest"])
            m.line([(6000, 2000), (6010, 2000), (6010, 2010), (6000, 2000)], ["landuse": "forest"]) // too small to be seen
            let (graph, s) = try m.sheet()
            var shapes: [UInt8: [Int]] = [:]
            let b = MapSheet.Bounds(south: 45.9, west: 10.9, north: 46.2, east: 11.3)
            s.eachShape(.near, in: b) { kind, lines in shapes[kind] = lines.map(\.count) }
            XCTAssertEqual(shapes[MapSheet.Shape.water]?.sorted(), [5, 6], "\(mixed)")
            XCTAssertEqual(shapes[MapSheet.Shape.wood], [5])
            XCTAssertGreaterThan(graph.edgeCount, 0)
        }
    }

    func testTilesShowWhatIsThere() throws {
        let (graph, s) = try town().sheet()
        let painter = MapPainter(graph: graph, sheets: [s])
        XCTAssertTrue(painter.covers(TestMap.at(3000, 200)))
        XCTAssertFalse(painter.covers(TestMap.at(100_000, 0)))
        for z in [7, 10, 13, 16] {
            // the tile around the town
            let n = pow(2, Double(z)), at = TestMap.at(100, 0), sn = sin(at.latitude * .pi / 180)
            let x = Int((at.longitude + 180) / 360 * n), y = Int((0.5 - log((1 + sn) / (1 - sn)) / (4 * .pi)) * n)
            let items = painter.tile(z: z, x: x, y: y, dark: true)
            XCTAssertEqual(items.isEmpty, z == 7, "zoom \(z)") // only a secondary road: from afar there is nothing
            for i in items { for l in i.lines { XCTAssertGreaterThan(l.count, 1) } }
            XCTAssertTrue(painter.tile(z: z, x: x + 40, y: y, dark: true).isEmpty)
        }
        let labels = MapSearch.labels(in: .init(south: 45.9, west: 10.9, north: 46.2, east: 11.3), zoom: 11, sheets: [s])
        XCTAssertEqual(labels.map(\.name).sorted(), ["Bad Tölz", "Kesselberg", "Kochel am See", "St 2072"])
    }

    /// Moving the map changes no name that stays on it, and the north gets its names as the south does.
    func testNamesStayWhereTheMapIsMoved() throws {
        var m = TestMap()
        m.way([(0, 0), (60_000, 0)], "secondary", name: "A")
        for x in 0..<30 { for y in 0..<30 { _ = m.node(Double(x) * 2000, Double(y) * 2000, ["place": "town", "name": "Stadt \(x) \(y)"]) } }
        let (_, s) = try m.sheet()
        let a = TestMap.at(0, 0), z = TestMap.at(60_000, 60_000)
        func names(_ from: Double, _ to: Double) -> Set<String> {
            let h = z.latitude - a.latitude, w = z.longitude - a.longitude
            return Set(MapSearch.labels(in: .init(south: a.latitude + h * from, west: a.longitude + w * from, north: a.latitude + h * to, east: a.longitude + w * to), zoom: 10, sheets: [s]).map(\.name))
        }
        let all = names(0, 1)
        XCTAssertGreaterThan(all.count, 10)
        XCTAssertLessThan(all.count, 200)
        XCTAssertFalse(names(0.6, 1).isEmpty)
        for step in stride(from: 0.0, through: 0.6, by: 0.05) { XCTAssertTrue(names(step, step + 0.4).isSubset(of: all)) }
        // each quarter has its share
        XCTAssertGreaterThan(names(0.5, 1).count * 2, names(0, 0.5).count)
    }

    func testABrokenFileIsNoSheet() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertNil(MapSheet(url))
        try Data(repeating: 7, count: 500).write(to: url)
        XCTAssertNil(MapSheet(url))
    }

    // MARK: the limit coming up

    private func road() throws -> RoadReport {
        var m = TestMap()
        m.way([(0, 0), (2000, 0)], "secondary", name: "A", ["maxspeed": "100"])
        m.way([(2000, 0), (3000, 0)], "secondary", name: "A", ["maxspeed": "50"])
        m.way([(3000, 0), (4000, 0)], "secondary", name: "A", ["maxspeed": "70"])
        m.way([(4000, 0), (5000, 0)], "secondary", name: "A")
        m.way([(5000, 0), (6000, 0)], "secondary", name: "A", ["maxspeed": "30"])
        return RoadReport((0...60).map { TestMap.at(Double($0) * 100, 0) }, graph: try m.graph())
    }

    func testTheNextLimitIsShownInTimeToEaseOff() throws {
        let r = try road()
        XCTAssertNil(r.limitAhead(at: 1000, speed: 27.8, current: 100), "a kilometre away")
        let next = try XCTUnwrap(r.limitAhead(at: 1700, speed: 27.8, current: 100))
        XCTAssertEqual(next.kmh, 50)
        XCTAssertTrue(next.isLower)
        XCTAssertEqual(next.distance, 300, accuracy: 25)
        XCTAssertNil(r.limitAhead(at: 1700, speed: 8, current: 100), "slow: later is enough")
        XCTAssertNotNil(r.limitAhead(at: 1780, speed: 8, current: 100))
        let up = try XCTUnwrap(r.limitAhead(at: 2800, speed: 13.9, current: 50))
        XCTAssertEqual(up.kmh, 70)
        XCTAssertFalse(up.isLower)
        XCTAssertNil(r.limitAhead(at: 3900, speed: 19, current: 70), "nobody knows what comes: nothing is said")
        XCTAssertNil(r.limitAhead(at: 5500, speed: 8, current: 30))
    }
}
