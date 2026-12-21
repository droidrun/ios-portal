import XCTest
@testable import Autopilot

@MainActor
final class ReplyIslandTests: XCTestCase {
    func testAReplyIsShownAsOneParagraph() {
        XCTAssertEqual(ReplyIsland.shown("  Three apps\nare open.\n\nPhotos is in front. "), "Three apps are open. Photos is in front.")
    }

    func testALongReplyIsCutToFit() {
        let shown = ReplyIsland.shown(String(repeating: "word ", count: 100))
        XCTAssertEqual(shown.count, 220)
        XCTAssertTrue(shown.hasSuffix("…"))
    }
}
