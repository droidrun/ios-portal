import XCTest
@testable import Autopilot

@MainActor
final class ReplyWindowTests: XCTestCase {
    private let key = "windowReplies"
    private var saved: Any?

    override func setUp() async throws {
        saved = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.removeObject(forKey: key)
    }

    override func tearDown() async throws { UserDefaults.standard.set(saved, forKey: key) }

    func testTheWindowIsOnOnlyWhereNoIslandShowsReplies() {
        XCTAssertEqual(SkydiveController().windowReplies, !ReplyIsland.available)
    }

    func testTheUsersChoiceIsKept() {
        for choice in [true, false] {
            SkydiveController().windowReplies = choice
            XCTAssertEqual(SkydiveController().windowReplies, choice)
        }
    }
}
