import Foundation

/// Names every encoded picture with a millisecond stamp carried in an H.264 SEI message. The server
/// answers with the stamp of the picture it looked at, so stamps must be unique and strictly increasing.
final class CaptureStamp {
    static let ntpEpochOffsetMs: Int64 = 2_208_988_800_000
    private static let id: [UInt8] = [0x76, 0x8b, 0xb5, 0x8b, 0x6d, 0x65, 0x47, 0x3f, 0xa6, 0x8d, 0x53, 0x54, 0x49, 0x4d, 0x45, 0x03]

    private let originNtpMs: Int64
    private let originNs: Int64
    private var last: Int64 = 0
    private let lock = NSLock()

    init(wallClockMs: Int64, originNs: Int64) {
        originNtpMs = wallClockMs + Self.ntpEpochOffsetMs
        self.originNs = originNs
    }

    /// Stamp for a frame captured at `captureNs` (monotonic clock), never equal to an earlier one.
    func next(_ captureNs: Int64) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        last = max(last + 1, originNtpMs + (captureNs - originNs) / 1_000_000)
        return last
    }

    func elapsedUs(_ captureNs: Int64) -> Int64 { (captureNs - originNs) / 1_000 }

    /// One complete SEI NAL unit, start code included.
    static func sei(_ stampMs: Int64, _ elapsedUs: Int64) -> [UInt8] {
        var body = [UInt8](repeating: 0, count: 2 + 40)
        body[0] = 5 // user data unregistered
        body[1] = 40
        for (i, b) in id.enumerated() { body[2 + i] = b }
        let seconds = stampMs / 1000
        let fraction = ((stampMs % 1000) * (Int64(1) << 32) + 999) / 1000
        put(&body, 18, UInt64(truncatingIfNeeded: seconds), 4)
        put(&body, 22, UInt64(truncatingIfNeeded: fraction), 4)
        put(&body, 26, UInt64(bitPattern: elapsedUs), 8)
        put(&body, 34, UInt64(bitPattern: Int64.min), 8)
        var out: [UInt8] = [0, 0, 0, 1, 6]
        var zeros = 0
        for b in body {
            if zeros >= 2 && b <= 3 {
                out.append(3)
                zeros = 0
            }
            out.append(b)
            zeros = b == 0 ? zeros + 1 : 0
        }
        out.append(0x80)
        return out
    }

    /// Reads back the millisecond stamp of an SEI made by `sei`.
    static func stampOf(_ sei: [UInt8]) -> Int64? {
        var raw: [UInt8] = []
        var zeros = 0
        for i in 5..<sei.count {
            let v = sei[i]
            if zeros >= 2 && v == 3 {
                zeros = 0
                continue
            }
            raw.append(v)
            zeros = v == 0 ? zeros + 1 : 0
        }
        guard raw.count >= 26 else { return nil }
        func u32(_ at: Int) -> Int64 { (0..<4).reduce(Int64(0)) { ($0 << 8) | Int64(raw[at + $1]) } }
        return u32(18) * 1000 + u32(22) * 1000 / (Int64(1) << 32)
    }

    /// Inserts `sei` right before the first coded slice of an Annex B access unit.
    static func insert(_ unit: [UInt8], _ sei: [UInt8]) -> [UInt8] {
        var at = -1
        var i = 0
        while i + 3 < unit.count {
            if unit[i] == 0 && unit[i + 1] == 0 && unit[i + 2] == 1 {
                let type = unit[i + 3] & 0x1f
                if (1...5).contains(type) {
                    at = i > 0 && unit[i - 1] == 0 ? i - 1 : i
                    break
                }
                i += 3
            } else {
                i += 1
            }
        }
        if at < 0 { at = 0 }
        return Array(unit[..<at]) + sei + Array(unit[at...])
    }

    private static func put(_ to: inout [UInt8], _ at: Int, _ v: UInt64, _ bytes: Int) {
        for k in 0..<bytes { to[at + k] = UInt8(truncatingIfNeeded: v >> (8 * UInt64(bytes - 1 - k))) }
    }
}
