import XCTest
@testable import KawaNavCore

final class CarSizeTests: XCTestCase {
    /// 800 x 480 pixels, the screens made for motorcycles: Apple's panel leaves 175 points.
    func testFitsBesideThePanelOfASmallScreen() {
        for size in CarSize.allCases {
            XCTAssertLessThanOrEqual(size.scale(width: 175, height: 240) * CarSize.clusterWidth, 175)
            XCTAssertLessThanOrEqual(size.scale(width: 175, height: 240) * CarSize.badgeHeight, 200)
            XCTAssertLessThanOrEqual(size.scale(width: 90, height: 240) * CarSize.clusterWidth, 90)
        }
        XCTAssertEqual(CarSize.medium.scale(width: 175, height: 240), 240.0 / 260, accuracy: 0.001)
    }

    func testGrowsWithTheScreenAndTheChoice() {
        XCTAssertGreaterThan(CarSize.medium.scale(width: 700, height: 360), CarSize.medium.scale(width: 175, height: 240))
        for (w, h) in [(175.0, 240.0), (700, 360)] {
            XCTAssertLessThan(CarSize.small.scale(width: w, height: h), CarSize.medium.scale(width: w, height: h))
            XCTAssertLessThan(CarSize.medium.scale(width: w, height: h), CarSize.large.scale(width: w, height: h))
        }
    }

    /// Before its first layout the map has no size.
    func testUnknownScreen() { XCTAssertEqual(CarSize.medium.scale(width: 0, height: 0), 1) }
}
