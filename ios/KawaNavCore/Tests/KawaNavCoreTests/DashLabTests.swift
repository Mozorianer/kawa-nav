import XCTest
@testable import KawaNavCore

final class DashLabTests: XCTestCase {
    func testNotices() {
        XCTAssertEqual(KawaProtocol.hex(DashLab.noticeFrame(category: 1, on: true), separator: ""), "120800FFFF0A1200FF010100000000")
        XCTAssertEqual(KawaProtocol.hex(DashLab.noticeFrame(category: 6, on: false), separator: ""), "120800FFFF0A1202FF060000000000")
    }

    func testTextRidesOnTheTurnFrame() {
        let turn = KawaProtocol.naviFrame(turn: 1, metres: 40)
        let f = DashLab.textFrame("Straßenname", way: .turnText, turn: turn)
        XCTAssertEqual(Array(f[0..<25]), Array(turn[0..<25]))
        XCTAssertEqual(Array(f[25...]), [0x02, 0x72] + Array("Straßen".utf8))
        // a character is never cut in two
        XCTAssertEqual(Array(DashLab.textFrame("1234567ß", way: .turnData, turn: turn)[25...]), [0x05, 0x72] + Array("1234567".utf8) + [0])
        XCTAssertEqual(DashLab.textFrame("Song", way: .phoneName, turn: turn), KawaProtocol.phoneNameFrame("Song"))
    }

    func testOnlyHarmlessBytesGoOut() {
        func of(_ hex: String) -> DashLab.Refusal? { DashLab.refusal(KawaProtocol.parseHex(hex)) }
        XCTAssertEqual(of("0A 00 00"), .pairing)
        XCTAssertEqual(of("0A"), .pairing)
        XCTAssertEqual(of("48 2A 00 FF FF 05 09 01 0A"), .write)
        XCTAssertEqual(of("1B 0C 00 FF FF 05 4A 01"), .write)
        XCTAssertEqual(of("08 00 00"), .unknown)
        XCTAssertEqual(of("77 00 00"), .unknown)
        XCTAssertEqual(of("zz"), .notHex)
        XCTAssertEqual(DashLab.refusal([UInt8](repeating: 0x14, count: 46)), .tooLong)
        XCTAssertNil(of("14 08 00 FF FF"))
        XCTAssertNil(of("41 00 00"))
        XCTAssertNil(DashLab.refusal(KawaProtocol.vehicleSettingsRead()))
    }

    func testTheChassisNumberIsNeverLogged() {
        XCTAssertFalse(DashLab.mayLog([0x03, 1, 2]))
        XCTAssertTrue(DashLab.mayLog([0x20, 0, 0, 0x14, 0]))
        XCTAssertEqual(DashLab.answer([0x20, 0, 0, 0x14, 1])?.result, 1)
        XCTAssertNil(DashLab.answer([0x41, 0, 0, 0x14, 1]))
    }

    func testTheLogStaysAndStartsAgainWhenFull() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = LogFile(folder: folder, limit: 200)
        log.add("first")
        XCTAssertEqual(log.last(5).count, 1)
        XCTAssertTrue(LogFile(folder: folder, limit: 200).text().hasSuffix("  first\n"))
        for i in 0..<40 { log.add("line \(i)") }
        let lines = log.last(100)
        XCTAssertTrue(lines.last!.hasSuffix("line 39"))
        XCTAssertLessThan(lines.count, 20)
        log.clear()
        XCTAssertEqual(log.text(), "")
        log.add("again")
        XCTAssertEqual(log.last(5).count, 1)
    }
}
