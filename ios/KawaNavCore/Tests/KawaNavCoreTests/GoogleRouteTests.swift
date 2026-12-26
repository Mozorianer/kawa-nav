@testable import KawaNavCore
import XCTest

/// The same links as in the Android app's GoogleRouteTest.
final class GoogleRouteTests: XCTestCase {

    private func text(_ link: String) -> String? {
        GoogleRoute.stops(link)?.map { s in
            (s.isShaping ? "~" : "") + (s.isPosition ? "position" : s.name) + (s.at.map { "(\($0.latitude) \($0.longitude))" } ?? "")
        }.joined(separator: " | ")
    }

    func testALongLinkHasNamesAndPlaces() {
        let l = "https://www.google.com/maps/dir/Bad+T%C3%B6lz/Sylvenstein%2FDamm,+Lenggries/Tegernsee/@47.6,11.5,11z/"
            + "data=!3m1!4b1!4m25!4m24!1m10!1m1!1s0x479d:0x41d!2m2!1d11.5567!2d47.7603!3m4!1m2!1d11.6!2d47.7!3s0x1:0x2"
            + "!1m5!1m1!1s0x479e:0x5!2m2!1d11.5461!2d47.5807!1m5!1m1!1s0x479f:0x6!2m2!1d11.756!2d47.71!3e0?entry=ttu"
        XCTAssertEqual(text(l), "Bad Tölz(47.7603 11.5567) | ~(47.7 11.6) | Sylvenstein/Damm, Lenggries(47.5807 11.5461) | Tegernsee(47.71 11.756)")
    }

    func testTheRidersPositionAndPlainCoordinates() {
        XCTAssertEqual(text("https://www.google.com/maps/dir//47.71,11.756/@47.6,11.5,11z"), "position | (47.71 11.756)")
        XCTAssertEqual(text("https://www.google.de/maps/dir/47.1,9.5/47.2,+9.6/"), "(47.1 9.5) | (47.2 9.6)")
        XCTAssertEqual(text("https://www.google.com/maps/dir/My+Location/Tegernsee/data=!4m9!4m8!1m1!4e1!1m5!1m1!1s0x479f:0x6!2m2!1d11.756!2d47.71!3e0"),
                       "position | Tegernsee(47.71 11.756)")
        XCTAssertEqual(text("https://www.google.com/maps/dir/Bad+T%C3%B6lz/Tegernsee/data=!4m2!4m1!3e0"), "Bad Tölz | Tegernsee")
    }

    func testLinksWithParameters() {
        XCTAssertEqual(text("https://www.google.com/maps/dir/?api=1&origin=47.1%2C9.5&waypoints=47.3,9.7%7Cvia:Sankt+Anton&destination=Tegernsee&travelmode=driving"),
                       "(47.1 9.5) | (47.3 9.7) | Sankt Anton | Tegernsee")
        XCTAssertEqual(text("https://www.google.com/maps/dir/?api=1&destination=Vaduz"), "position | Vaduz")
        XCTAssertEqual(text("https://maps.google.com/maps?saddr=47.1,9.5&daddr=Chur+to:46.5,9.8&dirflg=d"), "(47.1 9.5) | Chur | (46.5 9.8)")
        XCTAssertEqual(text("https://consent.google.com/m?continue=https%3A%2F%2Fwww.google.com%2Fmaps%2Fdir%2F%3Fapi%3D1%26destination%3DVaduz&gl=DE"), "position | Vaduz")
    }

    func testWhatGooglesAppShares() {
        XCTAssertEqual(text("https://maps.google.com/?geocode=FWCwzgIdYPWQAA%3D%3D;FdDfygIdkGqRACkBAgM%3D;FaCIxQIdwHZq_w%3D%3D&daddr=Chur,+Schweiz+to:St.+Moritz,+Via+Maistra+12,+Schweiz&saddr=47.1,9.5&dirflg=d&g_st=iw"),
                       "(47.1 9.5) | Chur, Schweiz(46.85 9.53) | St. Moritz, Via Maistra 12, Schweiz(46.5 -9.8)")
    }

    func testOtherLinksAreNoRoutes() {
        for l in ["", "https://maps.app.goo.gl/abc", "https://www.google.com/maps/place/Vaduz/@47.14,9.52,17z/data=!3d47.14!4d9.52",
                  "https://example.com/maps/dir/47.1,9.5/47.2,9.6", "https://google.com.example.org/maps/dir/47.1,9.5/47.2,9.6",
                  "https://www.google.com/maps/dir/47.1,9.5/", "geo:47.14,9.52", "https://www.google.com/maps/dir/A/B/data=!4m999999!4m!!m"] {
            if l.hasSuffix("!!m") { XCTAssertEqual(text(l), "A | B") } else { XCTAssertNil(text(l), l) }
        }
    }

    func testAPlace() {
        let forward = "https://www.google.com/maps/place/M%C3%B6venpick+Hotel/@24.7640000,46.6530000,17z/data=!3m1!4b1!4m9!3m8!1s0x3e2e:0x6b3c!5m2!4m1!1i2!8m2!3d24.7640327!4d46.6532401!16s"
        XCTAssertEqual(GoogleRoute.place(link: forward), .init(at: .init(latitude: 24.7640327, longitude: 46.6532401), name: "Mövenpick Hotel"))
        XCTAssertEqual(GoogleRoute.place(link: "https://maps.google.com/?q=Hauptstra%C3%9Fe+12,+9490+Vaduz&ftid=0x479b3:0x1")?.name, "Hauptstraße 12, 9490 Vaduz")
        XCTAssertEqual(GoogleRoute.place(link: "https://www.google.com/maps/@47.1410,9.5209,15z")?.at, .init(latitude: 47.141, longitude: 9.5209))
        XCTAssertNil(GoogleRoute.place(link: "https://example.com/maps/place/Vaduz"))
    }

    func testOnlyGooglesShortLinksAreOpened() {
        XCTAssertEqual(GoogleRoute.link(in: "Gasthaus Sonne\nhttps://maps.app.goo.gl/XvXu?g_st=iw"), "https://maps.app.goo.gl/XvXu?g_st=iw")
        XCTAssertNil(GoogleRoute.link(in: "Gasthaus Sonne"))
        XCTAssertTrue(GoogleRoute.isShort("https://maps.app.goo.gl/XvXu?g_st=iw"))
        for l in ["http://maps.app.goo.gl/abc", "https://example.com/maps", "https://maps.app.goo.gl.example.com/a"] { XCTAssertFalse(GoogleRoute.isShort(l)) }
    }

    func testPointsKeepGoogleOnTheRoute() throws {
        XCTAssertEqual(GoogleRoute.between([], length: 9000), [])
        XCTAssertEqual(GoogleRoute.between([20_000], length: 38_000), [5000, 10_000, 15_000, 20_000, 29_000])
        let many = GoogleRoute.between([70_000, 30_000], length: 200_000)
        XCTAssertEqual(many.count, GoogleRoute.mostBetween)
        XCTAssertTrue(many.contains(70_000) && many.contains(30_000))
        let line = [Coordinate(latitude: 47, longitude: 11), Coordinate(latitude: 47.1, longitude: 11), Coordinate(latitude: 47.2, longitude: 11)]
        let link = try XCTUnwrap(GoogleRoute.link(line: line, stops: [line[1]])), back = try XCTUnwrap(GoogleRoute.stops(link.absoluteString))
        XCTAssertEqual(back.count, 5)
        XCTAssertEqual(try XCTUnwrap(back[2].at).latitude, 47.1, accuracy: 1e-5)
    }
}
