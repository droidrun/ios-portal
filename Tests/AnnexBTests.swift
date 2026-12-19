import XCTest
@testable import Skydive

final class AnnexBTests: XCTestCase {
    private func unit(_ kind: UInt8, _ body: [UInt8]) -> Data { Data([kind << 1, 1] + body) }
    private func stream(_ units: [Data]) -> Data { units.reduce(Data()) { $0 + Data([0, 0, 0, 1]) + $1 } }

    func testSplitsUnitsAtStartCodes() {
        let units = [unit(AnnexB.vps, [1]), unit(AnnexB.sps, [2, 3]), unit(AnnexB.pps, [4]), unit(20, [5, 6, 7])]
        XCTAssertEqual(AnnexB.units(stream(units)), units)
        XCTAssertEqual(AnnexB.units(Data()), [])
        XCTAssertEqual(AnnexB.units(Data([9, 9, 9])), [])
    }

    func testTellsPicturesFromParameterSets() {
        XCTAssertEqual(AnnexB.kind(unit(AnnexB.sps, [])), AnnexB.sps)
        XCTAssertTrue(AnnexB.isPicture(unit(1, [])))
        XCTAssertTrue(AnnexB.isPicture(unit(20, [])))
        XCTAssertFalse(AnnexB.isPicture(unit(AnnexB.pps, [])))
    }

    func testLengthPrefixes() {
        let joined = AnnexB.lengthPrefixed([Data([1, 2, 3]), Data([4])])
        XCTAssertEqual([UInt8](joined), [0, 0, 0, 3, 1, 2, 3, 0, 0, 0, 1, 4])
    }
}
