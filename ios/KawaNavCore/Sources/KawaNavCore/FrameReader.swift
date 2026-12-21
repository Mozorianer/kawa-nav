import Foundation

/// Bounds-checked reads from meter frames. Frames are a 5-byte header ([0] type, [1] length − 3,
/// [2] counter, [3..4] echoed request or FF) followed by 10-byte blocks: [marker][block id][8 data
/// bytes], marker 05 for data, FF when the block is absent. A port of `FrameReader.java`: a read
/// past the end gives −1, as there.
enum FrameReader {
    static let blockMarker = 0x05

    /// Unsigned byte, −1 past the end.
    static func u8(_ v: [UInt8], _ i: Int) -> Int {
        i >= 0 && i < v.count ? Int(v[i]) : -1
    }

    /// Big-endian unsigned 16 bit, −1 past the end.
    static func be16(_ v: [UInt8], _ i: Int) -> Int {
        if i < 0 || i + 1 >= v.count { return -1 }
        return Int(v[i]) << 8 | Int(v[i + 1])
    }

    /// Big-endian unsigned 32 bit, −1 past the end.
    static func be32(_ v: [UInt8], _ i: Int) -> Int64 {
        if i < 0 || i + 3 >= v.count { return -1 }
        return Int64(v[i]) << 24 | Int64(v[i + 1]) << 16 | Int64(v[i + 2]) << 8 | Int64(v[i + 3])
    }

    /// The bits of byte `i` under `mask`, shifted down; −1 past the end.
    static func bits(_ v: [UInt8], _ i: Int, _ mask: Int) -> Int {
        let b = u8(v, i)
        return b < 0 ? -1 : (b & mask) >> mask.trailingZeroBitCount
    }

    /// The block starting at `offset` (5, 15, 25…) is present: its marker is 05.
    static func blockPresent(_ v: [UInt8], _ offset: Int) -> Bool {
        u8(v, offset) == blockMarker
    }

    /// Start (marker index) of the 10-byte block holding byte `i`.
    static func blockOf(_ i: Int) -> Int {
        i < 5 ? -1 : 5 + (i - 5) / 10 * 10
    }

    /// Byte `i` exists and lies in a present block.
    static func inPresentBlock(_ v: [UInt8], _ i: Int) -> Bool {
        i < v.count && blockPresent(v, blockOf(i))
    }
}
