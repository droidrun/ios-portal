@testable import Autopilot
import XCTest

@MainActor
private final class Rig: SkydiveDevice, SkydiveLink {
    static let ms: Int64 = 1_000_000

    final class Timer {
        let at: Int64
        let block: () -> Void
        var cancelled = false

        init(at: Int64, block: @escaping () -> Void) {
            self.at = at
            self.block = block
        }
    }

    var now: Int64 = 1_000 * ms
    var sent: [JSON] = []
    var actions: [String] = []
    var timers: [Timer] = []
    var activations = 0
    var endedWith: (String?, Bool)?
    var controllable = true
    var pastes = false
    var interrupts = 0
    var logs: [String] = []
    var frames = 0
    var deferDown = false
    var pendingDown: (() -> Void)?
    var down = false
    var deferKeys = false
    var pendingKey: (() -> Void)?
    var deferTaps = false
    var pendingTap: (() -> Void)?
    var swipeOutcome = Outcome.done
    /// How the next taps end, in order; the ones after them succeed.
    var tapOutcomes: [Outcome] = []
    let pictures = Pictures(settleNs: 0)
    private var ids = 0
    private var batch = 0
    private let voice: Bool
    private(set) lazy var session = SkydiveSession(voice: voice, sessionId: "sess", pictures: pictures, device: self, link: self, drawing: drawing) { [unowned self] in
        defer { ids += 1 }
        return "e\(ids)"
    }

    let drawing: Drawing?

    init(voice: Bool = true, drawing: Drawing? = nil) {
        self.voice = voice
        self.drawing = drawing
    }

    // MARK: Device

    let width = 1080
    let height = 2316
    func canControl() -> Bool { controllable }

    func tap(_ x: Float, _ y: Float, holdMs: Int64, done: @escaping (Outcome) -> Void) {
        actions.append("tap \(Int(x)),\(Int(y)) \(holdMs)")
        now += holdMs * Self.ms
        let outcome = tapOutcomes.isEmpty ? Outcome.done : tapOutcomes.removeFirst()
        if deferTaps { pendingTap = { done(outcome) } } else { done(outcome) }
    }

    func touchDown(_ x: Float, _ y: Float, done: @escaping (Outcome) -> Void) {
        down = true
        actions.append("down \(Int(x)),\(Int(y))")
        if deferDown { pendingDown = { done(.done) } } else { done(.done) }
    }

    func touchMove(_ x: Float, _ y: Float, done: @escaping (Outcome) -> Void) {
        actions.append("move \(Int(x)),\(Int(y))")
        done(.done)
    }

    func touchUp(done: @escaping (Outcome) -> Void) {
        down = false
        actions.append("up")
        done(.done)
    }

    func touchPaused(_ ms: Int64) { actions.append("paused \(ms)") }

    func touchCancel() {
        guard down else { return }
        down = false
        actions.append("cancel")
    }

    func swipe(_ x1: Float, _ y1: Float, _ x2: Float, _ y2: Float, done: @escaping (Outcome) -> Void) {
        actions.append("swipe \(Int(x1)),\(Int(y1))->\(Int(x2)),\(Int(y2))")
        done(swipeOutcome)
    }

    func type(_ text: String, done: @escaping (Outcome) -> Void) {
        actions.append("type \(text)")
        done(pastes ? .pasted : .done)
    }

    func key(_ chord: KeyChord, done: @escaping (Outcome) -> Void) {
        actions.append("key \(chord)")
        if deferKeys { pendingKey = { done(.done) } } else { done(.done) }
    }

    func banner(_ text: String) { actions.append("banner \(text)") }
    func interrupted() { interrupts += 1 }

    // MARK: Link

    func send(_ message: JSON) -> Bool {
        sent.append(message)
        return true
    }

    func activated() { activations += 1 }
    func ended(_ message: String?, accessDenied: Bool) { endedWith = (message, accessDenied) }
    func nowNs() -> Int64 { now }

    func after(_ ms: Int64, _ block: @escaping () -> Void) -> () -> Void {
        let t = Timer(at: now + ms * Self.ms, block: block)
        timers.append(t)
        return { t.cancelled = true }
    }

    func wantFrame() { frames += 1 }
    var replies: [String] = []
    func reply(_ text: String) { replies.append(text) }
    /// Each new answer: how many replies came before it, and whether it followed typing.
    var answers: [(replies: Int, typed: Bool)] = []
    func answering(typed: Bool) { answers.append((replies.count, typed)) }
    func log(_ line: String) { logs.append(line) }

    // MARK: Helpers

    func advance(_ byMs: Int64) {
        let until = now + byMs * Self.ms
        while let next = timers.filter({ !$0.cancelled && $0.at <= until }).min(by: { $0.at < $1.at }) {
            timers.removeAll { $0 === next }
            now = max(now, next.at)
            next.block()
        }
        now = until
    }

    /// A picture captured now.
    func picture(_ stamp: Int64) {
        now += Self.ms
        pictures.add(stamp, 540, 1158, now)
    }

    func receive(_ json: String) { session.onMessage(json) }

    func ready(_ commands: (Int64, String)...) {
        var updates: [JSON] = []
        for (stamp, command) in commands {
            updates.append([
                "op": "ready",
                "command_id": "c\(batch)_\(updates.count)",
                "input_video_capture_ntp_ms": stamp,
                "command": Json.parse(command)!,
            ])
        }
        receive(Json.string(["type": "computer.commands", "batch_seq": batch, "updates": updates] as JSON))
        batch += 1
    }

    /// One list of statuses per message sent.
    func resultMessages() -> [[String]] {
        sent.filter { $0.str("type") == "computer.command.results" }
            .map { (($0["results"] as? [JSON]) ?? []).map { $0.str("status") } }
    }

    func results() -> [String] { resultMessages().flatMap { $0 } }

    func accept(_ text: JSON) {
        receive(Json.string(["type": "input.accepted", "delivery": "inference_transport",
                             "client_event_id": text.str("event_id"), "submission_id": text.str("submission_id")] as JSON))
    }

    func start() {
        session.start(nil)
        receive(#"{"type":"session.created","session":{"id":"sess"}}"#)
    }
}

@MainActor
final class SkydiveSessionTests: XCTestCase {
    private func move(_ x: Int, _ y: Int) -> String { #"{"type":"computer.move","x":{"absolute":\#(x)},"y":{"absolute":\#(y)}}"# }
    private let click = #"{"type":"computer.click","button":"left"}"#
    private let drag = #"{"type":"computer.drag","button":"left"}"#

    func testVoiceSessionGoesLiveOnHello() {
        let rig = Rig()
        rig.start()
        XCTAssertEqual(rig.activations, 1)
        XCTAssertTrue(rig.session.active)
    }

    func testClickTapsWhereThePointerWas() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.ready((10, move(100, 200)), (10, click))
        XCTAssertEqual(rig.actions, ["tap 201,401 45"])
        XCTAssertEqual(rig.results(), ["succeeded"])
        rig.advance(SkydiveSession.resultAfterInputMs)
        XCTAssertEqual(rig.results(), ["succeeded", "succeeded"])
        XCTAssertEqual(rig.frames, 1)
    }

    func testATapWhoseMoveWasLeftOutIsLeftOutTooWithoutStoppingWhatFollows() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.advance(5)
        rig.ready((10, move(100, 200)), (10, click))
        rig.advance(200)
        // An interruption forgets the pointer, and what was planned on the old picture still comes in after it.
        rig.receive(#"{"type":"computer.safety.started","check_id":"s1"}"#)
        rig.receive(#"{"type":"computer.safety.finished","check_id":"s1","outcome":"allowed"}"#)
        rig.ready((10, move(100, 300)), (10, click), (10, #"{"type":"computer.double_click"}"#),
                  (10, #"{"type":"computer.drag","button":"left"}"#))
        rig.advance(200)
        XCTAssertEqual(rig.actions.filter { $0.hasPrefix("tap") }.count, 1)
        XCTAssertEqual(Array(rig.results().suffix(4)), ["skipped", "skipped", "skipped", "skipped"])
        XCTAssertFalse(rig.logs.contains { $0.hasPrefix("Interrupt: failed") })
    }

    func testATapWithNoPointerOnACurrentPictureIsRefused() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.ready((10, click))
        XCTAssertEqual(rig.results(), ["failed"])
    }

    func testTapsPlannedOnOnePictureRunOneAfterAnother() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.ready((10, move(100, 200)), (10, click))
        rig.advance(500)
        rig.picture(11)
        // More taps planned on the first picture, then one on a picture taken during the run.
        rig.ready((10, move(300, 300)), (10, click), (10, move(50, 50)), (10, click))
        rig.advance(500)
        rig.ready((11, move(20, 20)), (11, click))
        rig.advance(500)
        XCTAssertEqual(rig.actions, ["tap 201,401 45", "tap 601,601 45", "tap 101,101 45", "tap 41,41 45"])
        XCTAssertEqual(rig.results(), Array(repeating: "succeeded", count: 8))
    }

    func testATapThatEndsAfterAnInterruptionLetsNoTapFollowBlind() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.deferTaps = true
        rig.ready((10, move(100, 200)), (10, click))
        rig.receive(#"{"type":"computer.safety.started","check_id":"s1"}"#)
        rig.deferTaps = false
        rig.pendingTap?()
        rig.receive(#"{"type":"computer.safety.finished","check_id":"s1","outcome":"allowed"}"#)
        rig.advance(500)
        rig.ready((10, move(300, 300)), (10, click))
        rig.advance(500)
        XCTAssertEqual(rig.actions.filter { $0.hasPrefix("tap") }, ["tap 201,401 45"])
    }

    func testADoubleTapThatEndsAfterAnInterruptionLetsNoTapFollowBlind() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.ready((10, move(100, 200)), (10, #"{"type":"computer.double_click"}"#))
        rig.deferTaps = true
        rig.advance(300)
        rig.receive(#"{"type":"computer.safety.started","check_id":"s1"}"#)
        rig.deferTaps = false
        rig.pendingTap?()
        rig.receive(#"{"type":"computer.safety.finished","check_id":"s1","outcome":"allowed"}"#)
        rig.advance(500)
        rig.ready((10, move(300, 300)), (10, click))
        rig.advance(500)
        XCTAssertEqual(rig.actions.filter { $0.hasPrefix("tap") }, ["tap 201,401 45", "tap 201,401 45"])
    }

    func testATapPlannedOnAnOlderPictureThanTheLastTapIsSkipped() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.picture(11)
        rig.ready((11, move(100, 200)), (11, click))
        rig.advance(500)
        rig.ready((10, move(300, 300)), (10, click))
        XCTAssertEqual(rig.actions.count, 1)
        XCTAssertEqual(rig.results(), ["succeeded", "succeeded", "skipped", "skipped"])
        rig.picture(12)
        rig.ready((12, move(300, 300)), (12, click))
        XCTAssertEqual(rig.actions.count, 2)
    }

    func testOnlyTapsFollowATapOnTheSamePicture() {
        let scroll = #"{"type":"computer.scroll","dx":0,"dy":-300}"#
        let longPress = #"{"type":"computer.click","button":"right"}"#
        for other in [scroll, #"{"type":"computer.text","text":"hi"}"#, longPress, #"{"type":"computer.drag"}"#] {
            let rig = Rig()
            rig.start()
            rig.picture(10)
            rig.ready((10, move(100, 200)), (10, click))
            rig.advance(500)
            rig.ready((10, other))
            rig.advance(500)
            XCTAssertEqual(rig.actions, ["tap 201,401 45"], other)
            XCTAssertEqual(rig.results(), ["succeeded", "succeeded", "skipped"], other)
        }
    }

    func testACommandLeftOutEndsTheRunOfTaps() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.ready((10, move(100, 200)), (10, click))
        rig.advance(500)
        // The tap after the typing was planned as if the typing had happened.
        rig.ready((10, #"{"type":"computer.text","text":"hi"}"#), (10, move(300, 300)), (10, click))
        rig.advance(500)
        XCTAssertEqual(rig.actions.count, 1)
        XCTAssertEqual(rig.results(), ["succeeded", "succeeded", "skipped", "skipped", "skipped"])
    }

    func testASkippedMoveNeverTurnsTheNextClickIntoADoubleTap() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.ready((10, move(100, 200)), (10, click))
        rig.advance(200)
        rig.ready((10, #"{"type":"computer.text","text":"hi"}"#), (10, move(300, 300)), (10, click))
        rig.advance(200)
        XCTAssertEqual(rig.actions.count, 1)
        XCTAssertEqual(rig.results(), ["succeeded", "succeeded", "skipped", "skipped", "skipped"])
    }

    func testTwoQuickClicksOnOnePictureMakeADoubleTap() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.ready((10, move(50, 50)), (10, click), (10, click))
        rig.advance(300)
        XCTAssertEqual(rig.actions.filter { $0.hasPrefix("tap") }.count, 2)
        XCTAssertEqual(rig.results(), ["succeeded", "succeeded", "succeeded"])
        // A third click is a tap of its own.
        rig.ready((10, click))
        rig.advance(300)
        XCTAssertEqual(rig.actions.filter { $0.hasPrefix("tap") }.count, 3)
        XCTAssertEqual(rig.results(), Array(repeating: "succeeded", count: 4))
    }

    func testDragHoldsMovesAndReleases() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.ready((10, move(10, 10)), (10, drag), (10, move(20, 30)))
        rig.picture(11)
        rig.ready((11, #"{"type":"computer.sleep","ms":100}"#), (11, #"{"type":"computer.release"}"#))
        rig.advance(400)
        XCTAssertEqual(rig.actions, ["down 21,21", "move 41,61", "paused 100", "up"])
        XCTAssertEqual(rig.results(), Array(repeating: "succeeded", count: 5))
    }

    func testNumbersTooLargeToHoldFailTheirCommand() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.ready((10, #"{"type":"computer.sleep","ms":1e20}"#))
        rig.advance(400)
        XCTAssertEqual(rig.results(), ["failed"])
        XCTAssertEqual((["at": 1e20] as JSON).int64("at", 7), 7)
        XCTAssertEqual((["at": 12.9] as JSON).int64("at", 7), 12)
    }

    func testInterruptsReachTheDevice() {
        let rig = Rig()
        rig.start()
        let before = rig.interrupts
        rig.session.windowChanged()
        XCTAssertEqual(rig.interrupts, before + 1)
    }

    func testPressInterruptedMidwayLetsGo() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.deferDown = true
        rig.ready((10, move(10, 10)), (10, drag))
        rig.session.windowChanged()
        rig.pendingDown!()
        XCTAssertEqual(rig.actions.last, "cancel")
        rig.advance(SkydiveSession.resultsGapMs + 2)
        XCTAssertEqual(rig.results(), ["succeeded", "skipped"])
        rig.picture(11)
        rig.ready((11, move(20, 30)))
        XCTAssertFalse(rig.actions.contains { $0.hasPrefix("move") })
    }

    func testAHeldFingerLetGoByAnInterruptionLeavesItsPictureOutOfDate() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.ready((10, move(10, 10)), (10, drag), (10, move(20, 30)))
        rig.advance(100)
        rig.receive(#"{"type":"computer.safety.started","check_id":"s1"}"#)
        rig.receive(#"{"type":"computer.safety.finished","check_id":"s1","outcome":"allowed"}"#)
        XCTAssertEqual(rig.actions.last { !$0.hasPrefix("banner") }, "cancel")
        rig.ready((10, move(300, 300)), (10, click))
        rig.advance(500)
        XCTAssertFalse(rig.actions.contains { $0.hasPrefix("tap") })
        rig.picture(11)
        rig.ready((11, move(300, 300)), (11, click))
        rig.advance(500)
        XCTAssertEqual(rig.actions.filter { $0.hasPrefix("tap") }.count, 1)
    }

    func testStopLetsGoOfAPressStillOnItsWay() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.deferDown = true
        rig.ready((10, move(10, 10)), (10, drag))
        rig.session.stop()
        XCTAssertEqual(rig.actions.last, "cancel")
        XCTAssertFalse(rig.down)
    }

    func testLogsLeaveOutWhatWasTyped() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.ready((10, move(10, 10)), (10, #"{"type":"computer.text","text":"hunter2"}"#), (10, #"{"type":"computer.press","key":"x"}"#))
        rig.advance(200)
        XCTAssertFalse(rig.logs.contains { $0.contains("hunter2") })
        XCTAssertTrue(rig.logs.contains { $0.hasPrefix("computer.text text=<7>") })
        XCTAssertTrue(rig.logs.contains { $0.hasPrefix("computer.press key=<1>") })
        XCTAssertTrue(rig.logs.contains { $0.hasPrefix("computer.move x=") && !$0.contains("x=<") })
    }

    func testAnythingButMotionWhileHoldingFailsAndLetsGo() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.ready((10, move(10, 10)), (10, drag), (10, #"{"type":"computer.text","text":"x"}"#))
        XCTAssertEqual(rig.actions, ["down 21,21", "cancel"])
        XCTAssertEqual(rig.results(), ["succeeded", "succeeded", "failed"])
    }

    func testScrollsOncePerPicture() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.ready((10, #"{"type":"computer.scroll","dx":0,"dy":-300}"#), (10, #"{"type":"computer.scroll","dx":0,"dy":-300}"#))
        rig.advance(200)
        XCTAssertEqual(rig.actions.count, 1)
        XCTAssertTrue(rig.actions[0].hasPrefix("swipe 540,1158->540,558"))
        XCTAssertEqual(rig.results(), ["succeeded", "skipped"])
    }

    func testADoubleTapWhoseSecondTapFailsLeavesItsPictureOutOfDate() {
        for second in [Outcome.refused, .invalid] {
            let rig = Rig()
            rig.start()
            rig.picture(10)
            rig.tapOutcomes = [.done, second]
            rig.ready((10, move(100, 200)), (10, #"{"type":"computer.double_click"}"#))
            rig.advance(500)
            XCTAssertEqual(rig.results(), ["succeeded", second == .refused ? "skipped" : "failed"])
            rig.ready((10, move(300, 300)), (10, click))
            rig.advance(500)
            XCTAssertEqual(rig.actions.filter { $0.hasPrefix("tap") }.count, 2)
            rig.picture(11)
            rig.ready((11, move(300, 300)), (11, click))
            rig.advance(500)
            XCTAssertEqual(rig.actions.filter { $0.hasPrefix("tap") }.count, 3)
        }
    }

    func testGoingHomeAtTheStartPutsEarlierPicturesOutOfDate() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.deferKeys = true
        rig.advance(50)
        rig.session.goHome()
        rig.ready((10, move(300, 300)), (10, click))
        rig.advance(100)
        rig.pendingKey?()
        let framesAsked = rig.frames
        rig.advance(500)
        XCTAssertEqual(rig.frames - framesAsked, 1)
        rig.ready((10, move(300, 300)), (10, click))
        rig.advance(500)
        XCTAssertEqual(rig.actions.filter { $0.hasPrefix("tap") }.count, 0)
        rig.picture(11)
        rig.ready((11, move(300, 300)), (11, click))
        rig.advance(500)
        XCTAssertEqual(rig.actions.filter { $0.hasPrefix("tap") }.count, 1)
    }

    func testAnInputThatFailedPartwayLeavesItsPictureOutOfDate() {
        let scroll = #"{"type":"computer.scroll","dx":0,"dy":-300}"#
        for (outcome, tapsAfter) in [(Outcome.invalid, 1), (.partial, 0)] {
            let rig = Rig()
            rig.start()
            rig.picture(10)
            rig.swipeOutcome = outcome
            rig.advance(50)
            rig.ready((10, scroll))
            XCTAssertEqual(rig.results(), ["failed"])
            let framesAsked = rig.frames
            rig.advance(500)
            XCTAssertEqual(rig.frames - framesAsked, outcome == .partial ? 1 : 0)
            rig.ready((10, move(300, 300)), (10, click))
            rig.advance(500)
            XCTAssertEqual(rig.actions.filter { $0.hasPrefix("tap") }.count, tapsAfter)
            rig.picture(11)
            rig.ready((11, move(300, 300)), (11, click))
            rig.advance(500)
            XCTAssertEqual(rig.actions.filter { $0.hasPrefix("tap") }.count, tapsAfter + 1)
        }
    }

    func testHeldModifiersJoinTheNextKey() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.ready(
            (10, #"{"type":"computer.hold","key":"leftCommand"}"#),
            (10, #"{"type":"computer.press","key":"a"}"#),
            (10, #"{"type":"computer.release","key":"cmd"}"#),
            (10, #"{"type":"computer.press","key":"Delete"}"#),
            (10, #"{"type":"computer.text","text":"hi"}"#)
        )
        rig.advance(200)
        XCTAssertEqual(rig.actions, [
            "key KeyChord(key=a, cmd=true, ctrl=false, alt=false, shift=false)",
            "key KeyChord(key=backspace, cmd=false, ctrl=false, alt=false, shift=false)",
            "type hi",
        ])
        XCTAssertEqual(rig.results(), Array(repeating: "succeeded", count: 5))
    }

    func testDoubleClickStopsWhenInterruptedBetweenTaps() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.ready((10, move(50, 50)), (10, #"{"type":"computer.double_click"}"#))
        XCTAssertEqual(rig.actions.filter { $0.hasPrefix("tap") }.count, 1)
        rig.session.windowChanged()
        rig.advance(300)
        XCTAssertEqual(rig.actions.filter { $0.hasPrefix("tap") }.count, 1)
        XCTAssertEqual(rig.results(), ["succeeded", "skipped"])
    }

    func testDoubleClickStopsOnAProtectedScreen() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.ready((10, move(50, 50)), (10, #"{"type":"computer.double_click"}"#))
        rig.controllable = false
        rig.advance(300)
        XCTAssertEqual(rig.actions.filter { $0.hasPrefix("tap") }.count, 1)
        XCTAssertEqual(rig.results(), ["succeeded", "skipped"])
    }

    func testResultsThatComeUpTogetherGoOutAsOneMessage() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.deferKeys = true
        rig.ready((10, #"{"type":"computer.press","key":"a"}"#))
        // Planned while the key is still going down, so their results come up the moment it is done.
        let move = #"{"type":"computer.move","x":{"absolute":100},"y":{"absolute":100}}"#
        rig.ready((10, move), (10, move))
        rig.ready((10, move))
        XCTAssertEqual(rig.resultMessages(), [])
        rig.pendingKey!()
        rig.advance(200)
        XCTAssertEqual(rig.resultMessages().map(\.count), [4])
    }

    func testManyResultsTogetherGoOutInSmallMessages() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.deferKeys = true
        rig.ready((10, #"{"type":"computer.press","key":"a"}"#))
        let move = #"{"type":"computer.move","x":{"absolute":100},"y":{"absolute":100}}"#
        for _ in 0..<45 { rig.ready((10, move)) }
        // A safety check interrupts, so everything planned is skipped the moment the key is done.
        rig.receive(#"{"type":"computer.safety.started","check_id":"s1"}"#)
        rig.pendingKey!()
        rig.advance(200)
        XCTAssertEqual(rig.resultMessages().map(\.count), [16, 16, 14])
        XCTAssertEqual(rig.results().filter { $0 == "skipped" }.count, 45)
    }

    func testResultsThatFollowCloselyGoOutTogether() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        // Each arrives on its own, as when the server lets go of what it held back.
        for _ in 0..<5 { rig.ready((9, #"{"type":"computer.press","key":"a"}"#)) }
        XCTAssertEqual(rig.resultMessages().map(\.count), [1])
        rig.advance(SkydiveSession.resultsGapMs + 2)
        XCTAssertEqual(rig.resultMessages().map(\.count), [1, 4])
    }

    func testAnErrorWhileTheSessionRunsDropsWhatWasPlannedAndKeepsTheSession() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.deferKeys = true
        rig.ready((10, #"{"type":"computer.press","key":"a"}"#), (10, #"{"type":"computer.press","key":"b"}"#))
        rig.receive(#"{"type":"error","error":{"code":"limit_exceeded","message":"Too many commands are awaiting results."}}"#)
        XCTAssertTrue(rig.logs.contains("Server error limit_exceeded: Too many commands are awaiting results."))
        rig.pendingKey!()
        rig.advance(200)
        XCTAssertNil(rig.endedWith)
        XCTAssertEqual(rig.actions.filter { $0.hasPrefix("key") }.count, 1)
        XCTAssertEqual(rig.results().last, "skipped")
        // ChatGPT looks again and goes on.
        rig.deferKeys = false
        rig.picture(11)
        rig.ready((11, #"{"type":"computer.press","key":"b"}"#))
        rig.advance(200)
        XCTAssertEqual(rig.results().last, "succeeded")
    }

    func testAnErrorAboutTheUsersOwnInstructionEndsTheSession() {
        let rig = Rig()
        rig.start()
        XCTAssertTrue(rig.session.say("go back"))
        let sent = rig.sent.last { $0.str("type") == "input.text.append" }!
        rig.receive(Json.string(["type": "error", "error": ["code": "limit_exceeded", "message": "x",
                                                            "client_event_id": sent.str("event_id")] as JSON] as JSON))
        XCTAssertEqual(rig.endedWith?.0, "ChatGPT ended the session (limit_exceeded)")
    }

    func testAResultOnItsOwnIsSentAtOnce() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.ready((10, #"{"type":"computer.press","key":"a"}"#))
        rig.advance(200)
        rig.picture(11)
        rig.ready((11, #"{"type":"computer.press","key":"b"}"#))
        rig.advance(200)
        XCTAssertEqual(rig.resultMessages(), [["succeeded"], ["succeeded"]])
    }

    func testResultsStillWaitingGoOutBeforeTheSessionCloses() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.ready((10, #"{"type":"computer.press","key":"a"}"#), (10, #"{"type":"computer.hangup"}"#))
        rig.advance(200)
        let types = rig.sent.map { $0.str("type") }
        XCTAssertEqual(types.last, "session.close")
        XCTAssertEqual(rig.resultMessages(), [["succeeded", "succeeded"]])
        XCTAssertLessThan(types.firstIndex(of: "computer.command.results")!, types.firstIndex(of: "session.close")!)
    }

    func testAKeyInterruptedMidwayEndsTheChain() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.deferKeys = true
        rig.ready((10, #"{"type":"computer.press","key":"a"}"#))
        XCTAssertTrue(rig.session.say("go back"))
        rig.advance(30)
        rig.pendingKey!()
        rig.advance(200)
        rig.accept(rig.sent.last { $0.str("type") == "input.text.append" }!)
        rig.deferKeys = false
        rig.ready((10, #"{"type":"computer.press","key":"b"}"#))
        XCTAssertEqual(rig.actions.filter { $0.hasPrefix("key") }.count, 1)
        XCTAssertEqual(rig.results().last, "skipped")
    }

    func testEnterAfterTypingActsOnTheSameField() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.ready((10, #"{"type":"computer.text","text":"mobilerun"}"#), (10, #"{"type":"computer.press","key":"return"}"#))
        rig.advance(200)
        XCTAssertEqual(rig.actions, ["type mobilerun", "key KeyChord(key=enter, cmd=false, ctrl=false, alt=false, shift=false)"])
        XCTAssertEqual(rig.results(), ["succeeded", "succeeded"])
    }

    func testKeysPlannedWhileEarlierOnesGoInAreNotLeftOut() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.deferKeys = true
        rig.ready((10, #"{"type":"computer.press","key":"a"}"#))
        // Taken while the first key is still going in, so it doesn't show it yet.
        rig.picture(11)
        rig.advance(5)
        rig.deferKeys = false
        rig.ready((11, #"{"type":"computer.press","key":"b"}"#), (11, #"{"type":"computer.text","text":"cd"}"#))
        rig.pendingKey!()
        rig.advance(200)
        XCTAssertEqual(rig.actions.count, 3)
        XCTAssertEqual(rig.actions.last, "type cd")
        XCTAssertEqual(rig.results(), ["succeeded", "succeeded", "succeeded"])
    }

    func testAKeyLeftOutEndsTheRun() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.advance(5)
        rig.ready((10, #"{"type":"computer.press","key":"a"}"#))
        rig.advance(200)
        rig.controllable = false
        rig.ready((10, #"{"type":"computer.press","key":"b"}"#))
        rig.controllable = true
        // Typing "c" without the "b" before it would leave the wrong text.
        rig.ready((10, #"{"type":"computer.press","key":"c"}"#))
        rig.advance(200)
        XCTAssertEqual(rig.actions.filter { $0.hasPrefix("key") }.count, 1)
        XCTAssertEqual(rig.results(), ["succeeded", "skipped", "skipped"])
    }

    func testEnterAfterAPasteWaitsForANewPicture() {
        let rig = Rig()
        rig.pastes = true
        rig.start()
        rig.picture(10)
        rig.advance(5)
        rig.ready((10, #"{"type":"computer.text","text":"привет"}"#), (10, #"{"type":"computer.press","key":"return"}"#))
        rig.advance(200)
        // iOS may be asking whether to allow the paste, and Enter would answer that.
        XCTAssertEqual(rig.actions, ["type привет"])
        XCTAssertEqual(rig.results(), ["succeeded", "skipped"])
    }

    func testInkIsRefusedBecauseDrawingIsNotOffered() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.ready((10, #"{"type":"computer.annotations.clear"}"#), (10, #"{"type":"computer.ink","tool":"pen","points":["1,1","2,2"]}"#))
        XCTAssertTrue(rig.actions.isEmpty)
        XCTAssertEqual(rig.results(), ["succeeded", "failed"])
    }

    func testARefusedDrawingDoesNotStopWhatFollows() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.ready((10, #"{"type":"computer.rect","from":[20,90],"to":[520,420]}"#),
                  (10, #"{"type":"computer.label","text":"Three apps are open"}"#),
                  (10, #"{"type":"computer.line","from":[20,90],"to":[520,90]}"#))
        XCTAssertEqual(rig.results(), ["failed", "succeeded", "failed"])
        XCTAssertEqual(rig.replies, ["Three apps are open"])
    }

    func testADrawingOfAKindNotSeenBeforeDoesNotStopWhatFollows() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.ready((10, ##"{"type":"computer.fill","from":[20,900],"to":[520,1000],"style":{"fill":"#ffffffee"}}"##),
                  (10, #"{"type":"computer.oval","at":[100,100],"style":{"stroke":"red"}}"#),
                  (10, #"{"type":"computer.label","text":"The dock has four apps","style":{"color":"black"}}"#))
        XCTAssertEqual(rig.results(), ["failed", "failed", "succeeded"])
        XCTAssertEqual(rig.replies, ["The dock has four apps"])
    }

    func testInkIsDrawnWhereItWasPlannedAndItsWordsAreReadAloud() throws {
        let drawing = Drawing()
        let rig = Rig(drawing: drawing)
        rig.start()
        rig.picture(10)
        let note = #"{"type":"computer.ink","tool":"text1","points":["40,470"],"text":"391","color":"white","size":28}"#
        rig.ready((10, #"{"type":"computer.ink","tool":"bg","gesture":"on","points":[]}"#), (10, note),
                  (10, #"{"type":"computer.ink","tool":"bg","gesture":"off","points":[]}"#), (10, note),
                  (10, #"{"type":"computer.ink","tool":"pen","points":["1,1","2,2","3,3"]}"#),
                  (10, #"{"type":"computer.ink","tool":"sparkles","points":["1,1"]}"#),
                  (10, #"{"type":"computer.ink","tool":"pen","points":["1,1","here"]}"#))
        XCTAssertEqual(rig.results(), ["succeeded", "succeeded", "succeeded", "succeeded", "succeeded", "failed", "failed"])
        XCTAssertEqual(rig.replies.first, "391")
        XCTAssertTrue(rig.actions.isEmpty)
        XCTAssertEqual(drawing.marks.count, 2)
        guard case .text("391", let at, _, let size, true) = drawing.marks[0] else { return XCTFail("\(drawing.marks)") }
        let picture = try XCTUnwrap(rig.pictures.find(10))
        let scale = CGFloat(rig.width) / CGFloat(picture.width)
        XCTAssertEqual(at.x, 40.5 * scale, accuracy: 0.1)
        XCTAssertEqual(size, 28 * scale, accuracy: 0.1)
    }

    func testACardIsDrawnWithItsWordsAndCleared() {
        let drawing = Drawing()
        let rig = Rig(drawing: drawing)
        rig.start()
        rig.picture(10)
        let label = #"{"type":"computer.label","text":"Three apps","at":[30,100],"style":{"color":"black"}}"#
        // Words with no drawing are only a reply.
        rig.ready((10, label))
        XCTAssertTrue(drawing.marks.isEmpty)
        rig.ready((10, ##"{"type":"computer.fill","from":[20,90],"to":[520,420],"style":{"fill":"#ffffffee"}}"##),
                  (10, #"{"type":"computer.rect","from":[520,420],"to":[20,90]}"#),
                  (10, #"{"type":"computer.line","from":[20,200],"to":[520,200],"style":{"color":"red","width":2}}"#), (10, label))
        rig.advance(SkydiveSession.resultsGapMs + 1)
        XCTAssertEqual(rig.results(), Array(repeating: "succeeded", count: 5))
        XCTAssertEqual(drawing.marks.count, 4)
        guard case .box(let card, .some, nil, _) = drawing.marks[0], case .box(let frame, nil, .some, _) = drawing.marks[1],
              case .text("Three apps", _, _, _, false) = drawing.marks[3] else { return XCTFail("\(drawing.marks)") }
        XCTAssertEqual(card, frame)
        rig.ready((10, #"{"type":"computer.clear"}"#))
        XCTAssertTrue(drawing.marks.isEmpty)
    }

    func testClearingDrawingsSucceedsWithNothingDrawn() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.ready((10, #"{"type":"computer.clear"}"#), (10, #"{"type":"computer.annotations.clear"}"#))
        XCTAssertEqual(rig.results(), ["succeeded", "succeeded"])
    }

    func testLabelsAreReadAloud() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.ready((10, #"{"type":"computer.label","text":"Which one?"}"#))
        rig.receive(#"{"type":"computer.label.updated","label":{"text":"Opening Settings"}}"#)
        XCTAssertEqual(rig.replies, ["Which one?", "Opening Settings"])
        XCTAssertTrue(rig.answers.isEmpty)
    }

    func testTypedInstructionIsAnsweredByTheFirstOutputAfterItsReceipt() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.ready((10, #"{"type":"computer.label","text":"Opening Settings"}"#))
        XCTAssertTrue(rig.session.say("Open Clock instead"))
        let typed = rig.sent.last!
        // Output still on its way before ChatGPT has the instruction belongs to the old request.
        rig.receive(#"{"type":"computer.commands","batch_seq":1,"updates":[{"op":"begin","command_id":"b1","command_type":"computer.move"}]}"#)
        rig.receive(Json.string(["type": "input.accepted", "client_event_id": typed.str("event_id"), "delivery": "inference_transport"] as JSON))
        XCTAssertTrue(rig.answers.isEmpty)
        rig.ready((10, move(1, 1)))
        rig.ready((10, move(2, 2)))
        XCTAssertEqual(rig.answers.map(\.replies), [1])
        XCTAssertEqual(rig.answers.map(\.typed), [true])
    }

    func testOutputAfterAQuietSpellIsANewAnswer() {
        let rig = Rig()
        rig.start()
        rig.receive(#"{"type":"computer.label.updated","label":{"text":"A long story"}}"#)
        rig.advance(SkydiveSession.answerGapMs - 1)
        rig.receive(#"{"type":"computer.label.updated","label":{"text":"Same answer"}}"#)
        XCTAssertTrue(rig.answers.isEmpty)
        rig.advance(SkydiveSession.answerGapMs)
        rig.receive(#"{"type":"computer.label.updated","label":{"text":"Done"}}"#)
        XCTAssertEqual(rig.answers.map(\.replies), [2])
        XCTAssertEqual(rig.answers.map(\.typed), [false])
        XCTAssertEqual(rig.replies, ["A long story", "Same answer", "Done"])
    }

    func testTapsAfterAQuietSpellDontCutTheReply() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.ready((10, #"{"type":"computer.label","text":"Your move"}"#))
        rig.advance(SkydiveSession.answerGapMs)
        rig.picture(20)
        rig.ready((20, move(1, 1)), (20, click))
        XCTAssertTrue(rig.answers.isEmpty)
        // The first words after the pause still count as a new answer.
        rig.ready((20, #"{"type":"computer.label","text":"I won"}"#))
        rig.advance(SkydiveSession.resultAfterInputMs)
        XCTAssertEqual(rig.replies, ["Your move", "I won"])
        XCTAssertEqual(rig.answers.map(\.replies), [1])
        XCTAssertEqual(rig.answers.map(\.typed), [false])
    }

    func testCommandsWithoutNewInputOrQuietAreNoNewAnswer() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.ready((10, move(1, 1)))
        rig.ready((10, move(2, 2)), (10, click))
        XCTAssertTrue(rig.answers.isEmpty)
    }

    func testSafetyNoticeIsNotReadAloud() {
        let rig = Rig()
        rig.start()
        rig.receive(#"{"type":"computer.safety.started","check_id":"s1"}"#)
        rig.receive(#"{"type":"computer.label.updated","label":{"text":"Hidden while checking"}}"#)
        XCTAssertTrue(rig.actions.contains("banner \(SkydiveSession.safetyBanner)"))
        XCTAssertTrue(rig.replies.isEmpty)
    }

    func testSafetyNoticeComesDownWhenTheCheckEnds() {
        let rig = Rig()
        rig.start()
        rig.receive(#"{"type":"computer.safety.started","check_id":"s1"}"#)
        rig.receive(#"{"type":"computer.safety.finished","check_id":"s1","outcome":"allowed"}"#)
        XCTAssertEqual(rig.actions.suffix(2), ["banner \(SkydiveSession.safetyBanner)", "banner "])
        XCTAssertFalse(rig.session.closed)
    }

    func testVoiceStopEndsOnlyTheTurn() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.ready((10, move(1, 1)), (10, #"{"type":"computer.stop"}"#), (10, click))
        XCTAssertFalse(rig.session.closed)
        XCTAssertEqual(rig.results(), ["succeeded", "succeeded", "skipped"])
        XCTAssertTrue(rig.actions.isEmpty)
    }

    func testHangUpClosesTheSession() {
        let rig = Rig()
        rig.start()
        rig.ready((10, #"{"type":"computer.hangup"}"#))
        XCTAssertTrue(rig.session.closed)
        XCTAssertEqual(rig.sent.last?.str("type"), "session.close")
        XCTAssertNil(rig.endedWith?.0)
        XCTAssertEqual(rig.endedWith?.1, false)
    }

    func testTypedSessionWaitsForTheReceipt() {
        let rig = Rig(voice: false)
        rig.session.start("open settings")
        rig.receive(#"{"type":"session.created","session":{"id":"sess"}}"#)
        XCTAssertEqual(rig.sent.count, 1)
        XCTAssertEqual(rig.sent[0].str("type"), "input.text.append")
        XCTAssertEqual(rig.activations, 0)
        rig.accept(rig.sent[0])
        XCTAssertEqual(rig.activations, 1)
    }

    func testSteeringSkipsCommandsUntilReceived() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        XCTAssertTrue(rig.session.say("stop and go back"))
        XCTAssertFalse(rig.session.say("again"))
        rig.ready((10, move(1, 1)))
        XCTAssertEqual(rig.results(), ["skipped"])
    }

    func testEntitlementErrorBeforeStartIsAccessDenied() {
        let rig = Rig(voice: false)
        rig.session.start("hi")
        rig.receive(#"{"type":"error","error":{"code":"skydive_not_enabled","message":"x"}}"#)
        XCTAssertEqual(rig.endedWith?.1, true)
    }

    func testHandshakeTimesOut() {
        let rig = Rig()
        rig.session.start(nil)
        rig.advance(SkydiveSession.handshakeMs + 1)
        XCTAssertTrue(rig.session.closed)
        XCTAssertEqual(rig.endedWith?.0, "ChatGPT didn't respond")
    }

    func testRefusedScreensAreSkipped() {
        let rig = Rig()
        rig.start()
        rig.picture(10)
        rig.controllable = false
        rig.ready((10, move(1, 1)), (10, click))
        XCTAssertEqual(rig.results(), ["succeeded", "skipped"])
        XCTAssertTrue(rig.actions.isEmpty)
    }

    func testModifierNamesDropSides() {
        XCTAssertEqual(SkydiveSession.modifierName("leftCommand"), "cmd")
        XCTAssertEqual(SkydiveSession.modifierName("rightShift"), "shift")
        XCTAssertEqual(SkydiveSession.modifierName("option"), "alt")
        XCTAssertNil(SkydiveSession.modifierName("a"))
    }
}
