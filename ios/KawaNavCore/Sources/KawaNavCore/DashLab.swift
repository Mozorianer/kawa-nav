import Foundation

/// What the rider sends to the dash by hand to find out what it can show: the frames of the dash test and
/// the rules on what may go out. Nothing here is used while navigating.
public enum DashLab {
    /// Rideology changes nothing on a bike that moves faster than this, and neither does the dash test.
    public static let standingKmh = 5.0
    /// Notice categories to try: the ids are those of Apple's notification service (ANCS).
    public static let categories = Array(0...11)
    public static let call = 1, message = 6

    /// Where a text could go. Only the phone's name is known to be a text; the others are guesses: the turn
    /// frame's last ten bytes are empty, just the size of one more block.
    public enum TextWay: Int, CaseIterable {
        case phoneName, turnText, turnData
    }

    /// Call and message icon, 15 bytes (0x12).
    public static func noticeFrame(category: Int, on: Bool) -> [UInt8] {
        [0x12, 0x08, 0, 0xFF, 0xFF, 0x0A, 0x12, on ? 0 : 2, 0xFF, UInt8(category & 0xFF), on ? 1 : 0, 0, 0, 0, 0]
    }

    /// A text on one of the ways; `turn` is the turn frame it rides on. Eight bytes fit into that one.
    public static func textFrame(_ text: String, way: TextWay, turn: [UInt8]) -> [UInt8] {
        if way == .phoneName { return KawaProtocol.phoneNameFrame(text) }
        var b = turn
        guard b.count == 35 else { return b }
        b[25] = way == .turnText ? 0x02 : 0x05
        b[26] = 0x72
        var bytes = Array(text.utf8)
        while bytes.count > 8 || String(bytes: bytes, encoding: .utf8) == nil { bytes.removeLast() }
        for i in 0..<8 { b[27 + i] = i < bytes.count ? bytes[i] : (way == .turnText ? 0x20 : 0) }
        return b
    }

    public enum Refusal {
        case notHex, tooLong, pairing, unknown, write
    }

    /// Why bytes typed by hand must not go out, nil when they may: the frames that only show something, and
    /// the questions the app asks anyway. 0x0A would wipe the bike's pairings, and a write to the settings
    /// changes how it rides.
    public static func refusal(_ frame: [UInt8]?) -> Refusal? {
        guard let frame, let type = frame.first else { return .notHex }
        if frame.count > 45 { return .tooLong }
        if type == 0x0A { return .pairing }
        if [0x0B, 0x12, 0x13, 0x14].contains(type) { return nil }
        let questions = KawaProtocol.startup().map(\.frame)
        if questions.contains(frame) { return nil }
        return questions.contains { $0.first == type } ? .write : .unknown
    }

    /// The meter's streams, several a second while the engine runs: logged only when everything is.
    public static func isStream(_ type: Int) -> Bool { [0x45, 0x4A, 0x4B].contains(type) }

    /// A frame from the meter may be written down: all but the one with the chassis number.
    public static func mayLog(_ frame: [UInt8]) -> Bool {
        guard let type = frame.first else { return false }
        return Int(type) != BikeFrames.modelInfo
    }

    /// The meter's answer in words, for the log and the screen; nil when the frame is no answer.
    public static func answer(_ frame: [UInt8]) -> (type: Int, result: Int)? {
        guard frame.count > 4, Int(frame[0]) == BikeFrames.ack else { return nil }
        return (Int(frame[3]), Int(frame[4]))
    }
}
