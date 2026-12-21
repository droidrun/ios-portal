import XCTest
@testable import Autopilot

@MainActor
final class RunnerHandsTests: XCTestCase {
    private final class Fake: ScreenControl, @unchecked Sendable {
        var calls: [String] = []
        var own: Set<SystemAction> = [.home]
        let lostMessage = "lost"
        func info() async throws -> RunnerClient.Info { RunnerClient.Info(width: 440, height: 956) }
        func frame() async throws -> RunnerClient.Frame { throw RunnerClient.Failure.rejected("none") }
        var pathFailure: Error?
        func path(_ points: [[Double]]) async throws {
            let ends = [points.first, points.last].compactMap { $0 }.map { "\(Int($0[0])),\(Int($0[1]))" }
            calls.append("path \(ends.joined(separator: " to "))")
            if let pathFailure { throw pathFailure }
        }
        var pasting = false
        var holding = false
        var holdsTouches: Bool { holding }
        func touch(_ points: [[Double]], lift: Bool) async throws {
            let ends = (points.count > 1 ? [points[0], points[points.count - 1]] : points).map { "\(Int($0[0])),\(Int($0[1]))" }
            calls.append("\(lift ? "lift" : "touch") \(ends.joined(separator: " to "))")
        }
        func pastes(_ text: String) -> Bool { pasting }
        /// How long a paste waits between the clipboard and the keystroke, as the real one does.
        var pasteWaitNs: UInt64 = 0
        func type(_ text: String) async throws {
            if pasting, pasteWaitNs > 0 {
                calls.append("copy \(text)")
                try await Task.sleep(nanoseconds: pasteWaitNs)
            }
            calls.append("type \(text)")
        }
        func key(_ name: String, modifiers: [String]) async throws { calls.append("key \((modifiers + [name]).joined(separator: "+"))") }
        func home() async throws { calls.append("home") }
        func system(_ action: SystemAction) async throws -> Bool {
            guard own.contains(action) else { return false }
            calls.append("system \(action)")
            return true
        }
        var interruptions = 0
        func interrupted() { interruptions += 1 }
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

    func testInputAskedForBeforeAnInterruptionNeverReachesTheScreen() async {
        let outcome: Outcome = await withCheckedContinuation { c in
            hands.tap(100, 200, holdMs: 50) { c.resume(returning: $0) }
            hands.interrupted()
        }
        XCTAssertEqual(outcome, .refused)
        XCTAssertEqual(fake.calls, [])
    }

    func testSearchInterruptedAfterGoingHomeIsReportedAsPartial() async {
        var outcome: Outcome?
        hands.key(KeyChord(key: "spotlight")) { outcome = $0 }
        while fake.calls.isEmpty { await Task.yield() }
        hands.interrupted()
        while outcome == nil { await Task.yield() }
        XCTAssertEqual(outcome, .partial)
        XCTAssertEqual(fake.calls, ["home"])
    }

    func testAPasteInterruptedBeforeTheTextGoesInIsDropped() async {
        fake.pasting = true
        fake.pasteWaitNs = 1_000_000_000
        var outcome: Outcome?
        hands.type("привет") { outcome = $0 }
        while fake.calls.isEmpty { await Task.yield() }
        hands.interrupted()
        while outcome == nil { await Task.yield() }
        XCTAssertEqual(outcome, .refused)
        XCTAssertEqual(fake.calls, ["copy привет"])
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

    func testTextEnteredFromTheClipboardIsReportedAsPasted() async {
        func type(_ text: String) async -> Outcome {
            await withCheckedContinuation { c in hands.type(text) { c.resume(returning: $0) } }
        }
        let typed = await type("hello")
        fake.pasting = true
        let pasted = await type("привет")
        XCTAssertEqual([typed, pasted], [.done, .pasted])
        XCTAssertEqual(fake.calls, ["type hello", "type привет"])
    }

    func testAnActionWithNoWayToDoItIsInvalid() async {
        let outcome = await press("VolumeUp")
        XCTAssertEqual(outcome, .invalid)
        XCTAssertEqual(fake.calls, [])
    }

    func testAnInterruptionReachesWhatControlsTheScreen() {
        hands.interrupted()
        XCTAssertEqual(fake.interruptions, 1)
    }

    func testAnInputThatFailedPartwayIsReportedAsPartial() async {
        func swipe() async -> Outcome {
            await withCheckedContinuation { c in hands.swipe(100, 300, 100, 600) { c.resume(returning: $0) } }
        }
        fake.pathFailure = RunnerClient.Failure.partial("dropped")
        let cutShort = await swipe()
        fake.pathFailure = RunnerClient.Failure.rejected("no")
        let turnedDown = await swipe()
        XCTAssertEqual([cutShort, turnedDown], [.partial, .invalid])
    }

    func testOrdinaryChordsStayKeys() async {
        _ = await press("cmd+a")
        _ = await press("Escape")
        XCTAssertEqual(fake.calls, ["key cmd+a", "key escape"])
    }

    func testShiftStaysOnKeysThatOtherwiseTypeText() async {
        _ = await press("Tab")
        _ = await press("shift+Tab")
        _ = await press("shift+Enter")
        XCTAssertEqual(fake.calls, ["type \t", "key shift+tab", "key shift+enter"])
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

    private func down(_ x: Float, _ y: Float) async -> Outcome {
        await withCheckedContinuation { c in hands.touchDown(x, y) { c.resume(returning: $0) } }
    }

    func testAPressStaysDownWhereAFingerCanBeHeld() async {
        fake.holding = true
        let pressed = await down(100, 400)
        // Down at once, so what a long press brings up shows while it is held.
        XCTAssertEqual(fake.calls, ["touch 100,400"])
        let moved = await withCheckedContinuation { c in hands.touchMove(300, 420) { c.resume(returning: $0) } }
        let lifted = await withCheckedContinuation { c in hands.touchUp { c.resume(returning: $0) } }
        XCTAssertEqual([pressed, moved, lifted], [.done, .done, .done])
        XCTAssertEqual(fake.calls, ["touch 100,400", "touch 100,400 to 300,420", "lift 300,420"])
    }

    func testADragFromAnEdgeIsStillToldWhenItEnds() async {
        fake.holding = true
        _ = await drag(220, 950, 220, 650)
        XCTAssertEqual(fake.calls, ["system home"])
    }

    func testAnInterruptedPressIsLiftedBeforeTheNextOne() async {
        fake.holding = true
        _ = await down(100, 400)
        hands.interrupted()
        _ = await down(50, 500)
        XCTAssertEqual(fake.calls, ["touch 100,400", "lift 100,400", "touch 50,500"])
    }

    func testAPressInterruptedBeforeItLandsNeverReachesTheScreen() async {
        fake.holding = true
        var first: Outcome?
        hands.touchDown(100, 400) { first = $0 }
        hands.interrupted()
        let second = await down(50, 500)
        XCTAssertEqual([first, second], [.refused, .done])
        XCTAssertEqual(fake.calls, ["touch 50,500"])
        let lifted = await withCheckedContinuation { c in hands.touchUp { c.resume(returning: $0) } }
        XCTAssertEqual(lifted, .done)
        XCTAssertEqual(fake.calls, ["touch 50,500", "lift 50,500"])
    }

    func testACancelledPressIsLiftedEvenBeforeItLands() async {
        fake.holding = true
        hands.touchDown(100, 400) { _ in }
        hands.touchCancel()
        _ = await down(50, 500)
        XCTAssertEqual(fake.calls, ["touch 100,400", "lift 100,400", "touch 50,500"])
    }
}
