@testable import Autopilot
import XCTest

final class CaptureStampTests: XCTestCase {
    func testStampSurvivesTheRoundTrip() {
        XCTAssertEqual(CaptureStamp.stampOf(CaptureStamp.sei(3_950_123_456_789, 1234)), 3_950_123_456_789)
        for ms: Int64 in [0, 1, 999, 1000, 3_900_000_000_500] {
            XCTAssertEqual(CaptureStamp.stampOf(CaptureStamp.sei(ms, 0)), ms)
        }
    }

    func testSeiIsWellFormed() {
        let sei = CaptureStamp.sei(3_950_123_000_000, 0)
        XCTAssertEqual(Array(sei[0..<7]), [0, 0, 0, 1, 6, 5, 40])
        XCTAssertEqual(sei.last, 0x80)
        // No start code may appear inside the unit: every 00 00 is followed by an escape or a byte > 3.
        for i in 4..<(sei.count - 2) where sei[i] == 0 && sei[i + 1] == 0 {
            XCTAssertTrue(sei[i + 2] > 3 || sei[i + 2] == 3)
        }
    }

    func testInsertsBeforeTheFirstSliceAfterParameterSets() {
        let sps: [UInt8] = [0, 0, 0, 1, 0x67, 1, 2]
        let pps: [UInt8] = [0, 0, 0, 1, 0x68, 3]
        let idr: [UInt8] = [0, 0, 0, 1, 0x65, 9, 9, 9]
        let sei: [UInt8] = [0, 0, 0, 1, 6, 7]
        XCTAssertEqual(CaptureStamp.insert(sps + pps + idr, sei), sps + pps + sei + idr)
    }

    func testInsertsBeforeThreeByteStartCodes() {
        let slice: [UInt8] = [0, 0, 1, 0x41, 5, 5]
        let sei: [UInt8] = [0, 0, 0, 1, 6]
        XCTAssertEqual(CaptureStamp.insert(slice, sei), sei + slice)
    }

    func testStampsAlwaysIncrease() {
        let stamps = CaptureStamp(wallClockMs: 1_700_000_000_000, originNs: 0)
        let a = stamps.next(5_000_000)
        let b = stamps.next(5_000_000)
        let c = stamps.next(4_000_000)
        XCTAssertTrue(b > a && c > b)
        XCTAssertEqual(a, 1_700_000_000_000 + CaptureStamp.ntpEpochOffsetMs + 5)
    }

    func testEncodedPicturesMapBackToTheirCapture() {
        let recent = RecentCaptures()
        recent.add(1_000_000_000)
        recent.add(1_125_000_000)
        XCTAssertEqual(recent.nearest(to: 1_121_000_000), 1_125_000_000)
        XCTAssertEqual(recent.nearest(to: 5_000_000_000), 5_000_000_000)
    }
}
