import XCTest
@testable import Skydive

@MainActor
final class RunnerHandsTests: XCTestCase {
    private final class Fake: ScreenControl, @unchecked Sendable {
        var calls: [String] = []
        var own: Set<SystemAction> = [.home]
        let lostMessage = "lost"
        func info() async throws -> RunnerClient.Info { RunnerClient.Info(width: 440, height: 956) }
        func frame() async throws -> RunnerClient.Frame { throw RunnerClient.Failure.rejected("none") }
        func path(_ points: [[Double]]) async throws {
            let ends = [points.first, points.last].compactMap { $0 }.map { "\(Int($0[0])),\(Int($0[1]))" }
            calls.append("path \(ends.joined(separator: " to "))")
        }
        func type(_ text: String) async throws { calls.append("type \(text)") }
        func key(_ name: String, modifiers: [String]) async throws { calls.append("key \((modifiers + [name]).joined(separator: "+"))") }
        func home() async throws { calls.append("home") }
        func system(_ action: SystemAction) async throws -> Bool {
            guard own.contains(action) else { return false }
            calls.append("system \(action)")
            return true
        }
        func close() {}
    }

    private let fake = Fake()
    private lazy var hands = RunnerHands(client: fake, width: 440, height: 956)

    private func press(_ keys: String...) async -> Outcome {
        let chord = KeyChord.parse(keys)!
        return await withCheckedContinuation { c in hands.key(chord) { c.resume(returning: $0) } }
    }

    private func drag(_ x1: Float, _ y1: Float, _ x2: Float, _ y2: Float, pauseMs: Int64 = 0) async -> Outcome {
        hands.touchDown(x1, y1) { _ in }
        hands.touchMove(x2, y2) { _ in }
        if pauseMs > 0 { hands.touchPaused(pauseMs) }
        return await withCheckedContinuation { c in hands.touchUp { c.resume(returning: $0) } }
    }

    func testQuittingAnAppGoesHome() async {
        let quit = await press("cmd+q")
        let hide = await press("cmd+h")
        XCTAssertEqual(quit, .done)
        XCTAssertEqual(hide, .done)
        XCTAssertEqual(fake.calls, ["system home", "system home"])
    }

    func testTheAppSwitcherUsesTheControlsOwnWayWhenItHasOne() async {
        fake.own = [.home, .recents]
        _ = await press("cmd+tab")
        XCTAssertEqual(fake.calls, ["system recents"])
    }

    func testTheAppSwitcherIsASwipeOtherwise() async {
        _ = await press("cmd+tab")
        XCTAssertEqual(fake.calls, ["path 220,954 to 220,573"])
    }

    func testBackIsASwipeFromTheLeftEdge() async {
        _ = await press("cmd+[")
        XCTAssertEqual(fake.calls, ["path 0,478 to 330,478"])
    }

    func testAnActionWithNoWayToDoItIsInvalid() async {
        let outcome = await press("VolumeUp")
        XCTAssertEqual(outcome, .invalid)
        XCTAssertEqual(fake.calls, [])
    }

    func testOrdinaryChordsStayKeys() async {
        _ = await press("cmd+a")
        _ = await press("Escape")
        XCTAssertEqual(fake.calls, ["key cmd+a", "key escape"])
    }

    func testADragUpFromTheBottomEdgeGoesHome() async {
        let outcome = await drag(220, 948, 220, 500)
        XCTAssertEqual(outcome, .done)
        XCTAssertEqual(fake.calls, ["system home"])
    }

    func testADragUpFromTheBottomEdgeWithAPauseOpensTheAppSwitcher() async {
        fake.own = [.home, .recents]
        _ = await drag(220, 950, 220, 650, pauseMs: 1000)
        XCTAssertEqual(fake.calls, ["system recents"])
    }

    func testAShortWaitIsNotAPause() async {
        _ = await drag(220, 950, 220, 650, pauseMs: 300)
        XCTAssertEqual(fake.calls, ["system home"])
    }

    func testADragDownFromTheTopRightOpensControlCenter() async {
        _ = await drag(400, 20, 400, 450)
        XCTAssertEqual(fake.calls, ["path 387,0 to 387,525"])
    }

    func testADragElsewhereIsPlayedAsItIs() async {
        _ = await drag(100, 400, 300, 420)
        XCTAssertEqual(fake.calls, ["path 100,400 to 300,420"])
    }
}
