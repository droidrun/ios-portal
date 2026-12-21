import SwiftUI
import XCTest
@testable import Autopilot

final class MobilerunMarkTests: XCTestCase {
    private let mark = MobilerunMark().path(in: CGRect(x: 0, y: 0, width: 292.76, height: 292.76))

    func testEveryPieceOfTheMarkIsFilled() {
        XCTAssertTrue(mark.contains(CGPoint(x: 263, y: 243)), "the square")
        XCTAssertTrue(mark.contains(CGPoint(x: 20, y: 200)), "the left leg")
        XCTAssertTrue(mark.contains(CGPoint(x: 86, y: 120)), "the left bar")
        XCTAssertTrue(mark.contains(CGPoint(x: 135, y: 200)), "the middle leg")
        XCTAssertTrue(mark.contains(CGPoint(x: 200, y: 120)), "the right bar")
        XCTAssertTrue(mark.contains(CGPoint(x: 260, y: 100)), "the right arm")
    }

    func testTheGapsStayEmpty() {
        XCTAssertFalse(mark.contains(CGPoint(x: 200, y: 240)))
        XCTAssertFalse(mark.contains(CGPoint(x: 86, y: 240)))
        XCTAssertFalse(mark.contains(CGPoint(x: 30, y: 100)))
        XCTAssertFalse(mark.contains(CGPoint(x: 150, y: 60)))
    }

    func testItFillsTheBoxItIsGiven() {
        let box = mark.boundingRect
        XCTAssertEqual(box.minX, 0, accuracy: 0.5)
        XCTAssertEqual(box.maxX, 292.76, accuracy: 0.5)
        XCTAssertEqual(box.maxY, 274.2, accuracy: 0.5)
    }
}
