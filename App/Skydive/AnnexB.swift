import Foundation

/// HEVC as the screen stream delivers it: NAL units behind 4-byte start codes.
enum AnnexB {
    static let vps: UInt8 = 32
    static let sps: UInt8 = 33
    static let pps: UInt8 = 34

    /// The NAL units of one picture, without their start codes.
    static func units(_ data: Data) -> [Data] {
        var starts: [Int] = []
        let bytes = [UInt8](data)
        var i = 0
        while i + 4 <= bytes.count {
            if bytes[i] == 0, bytes[i + 1] == 0, bytes[i + 2] == 0, bytes[i + 3] == 1 {
                starts.append(i + 4)
                i += 4
            } else {
                i += 1
            }
        }
        return starts.enumerated().compactMap { n, start in
            let end = n + 1 < starts.count ? starts[n + 1] - 4 : bytes.count
            return end > start ? Data(bytes[start..<end]) : nil
        }
    }

    static func kind(_ unit: Data) -> UInt8 { ((unit.first ?? 0) >> 1) & 0x3F }

    /// Units that carry picture data, as against parameter sets and other notes.
    static func isPicture(_ unit: Data) -> Bool { kind(unit) < 32 }

    /// The units joined the way a decoder takes them: each behind its 4-byte big-endian length.
    static func lengthPrefixed(_ units: [Data]) -> Data {
        var out = Data(capacity: units.reduce(0) { $0 + $1.count + 4 })
        for unit in units {
            withUnsafeBytes(of: UInt32(unit.count).bigEndian) { out.append(contentsOf: $0) }
            out.append(unit)
        }
        return out
    }
}
