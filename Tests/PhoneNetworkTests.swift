@testable import Autopilot
import XCTest

/// A Simulator has no cellular, whatever the Mac is connected to.
final class PhoneNetworkTests: XCTestCase {
    func testStopsWaitingAtTheLimit() async {
        let start = ContinuousClock.now
        let up = await PhoneNetwork.wait(for: [.cellular], up: true, limit: .milliseconds(100))
        XCTAssertFalse(up)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(5))
    }

    func testSeesThatCellularIsOff() async {
        let off = await PhoneNetwork.wait(for: [.cellular], up: false, limit: .seconds(10))
        XCTAssertTrue(off)
        let only = await PhoneNetwork.onlyCellular()
        XCTAssertFalse(only)
    }
}
