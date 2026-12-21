@testable import Autopilot
import XCTest

final class PicturesTests: XCTestCase {
    func testKeepsPicturesForTheResponseWindowAtAnyFrameRate() {
        let p = Pictures(keepNs: 1_000)
        for i in Int64(0)..<600 { p.add(i + 1, 1, 1, i * 3) }
        XCTAssertNotNil(p.find(600 - 300))
        XCTAssertNil(p.find(600 - 400))
    }

    func testPicturesBeforeAnInputGoStale() {
        let p = Pictures(settleNs: 10)
        p.add(1, 540, 1158, 100)
        let before = p.find(1)!
        XCTAssertTrue(p.isFresh(before))
        p.inputDone(200)
        XCTAssertFalse(p.isFresh(before))
        XCTAssertFalse(p.hasFresh())
        p.add(2, 540, 1158, 205)
        XCTAssertFalse(p.isFresh(p.find(2)!))
        p.add(3, 540, 1158, 215)
        XCTAssertTrue(p.isFresh(p.find(3)!))
        XCTAssertTrue(p.hasFresh())
    }

    func testAPictureTakenBeforeAnInputSettledIsNotCurrent() {
        let p = Pictures(settleNs: 60)
        XCTAssertTrue(p.isCurrent(0))
        p.inputDone(1_000)
        XCTAssertFalse(p.isCurrent(1_000))
        XCTAssertFalse(p.isCurrent(1_059))
        XCTAssertTrue(p.isCurrent(1_060))
        XCTAssertEqual(p.freshAfter, 1_060)
    }

    func testIgnoresRepeatedStampsAndForgetsOldGenerations() {
        let p = Pictures(cap: 2)
        p.add(5, 1, 1, 1)
        p.add(5, 2, 2, 2)
        XCTAssertEqual(p.find(5)?.width, 1)
        p.add(6, 1, 1, 3)
        p.add(7, 1, 1, 4)
        XCTAssertNil(p.find(5))
        p.newGeneration()
        XCTAssertNil(p.find(7))
        p.add(8, 1, 1, 5)
        XCTAssertNotNil(p.find(8))
    }
}
