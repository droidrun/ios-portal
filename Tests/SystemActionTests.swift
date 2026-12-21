import XCTest
@testable import Autopilot

final class SystemActionTests: XCTestCase {
    private func action(_ keys: String...) -> SystemAction? { KeyChord.parse(keys).flatMap(SystemAction.from) }

    func testMacKeysForLeavingAnApp() {
        XCTAssertEqual(action("cmd+h"), .home)
        XCTAssertEqual(action("cmd+q"), .home)
        XCTAssertEqual(action("cmd+m"), .home)
        XCTAssertEqual(action("Home"), .home)
        XCTAssertEqual(action("Launchpad"), .home)
    }

    func testMacKeysForTheOtherActions() {
        XCTAssertEqual(action("cmd+tab"), .recents)
        XCTAssertEqual(action("alt+tab"), .recents)
        XCTAssertEqual(action("ctrl+up"), .recents)
        XCTAssertEqual(action("MissionControl"), .recents)
        XCTAssertEqual(action("cmd+space"), .spotlight)
        XCTAssertEqual(action("cmd+["), .back)
        XCTAssertEqual(action("browser_back"), .back)
        XCTAssertEqual(action("VolumeUp"), .volumeUp)
        XCTAssertEqual(action("AudioVolumeDown"), .volumeDown)
    }

    func testOrdinaryKeysStayKeys() {
        XCTAssertNil(action("h"))
        XCTAssertNil(action("q"))
        XCTAssertNil(action("ctrl+h"))
        XCTAssertNil(action("cmd+shift+h"))
        XCTAssertNil(action("shift+Home"))
        XCTAssertNil(action("cmd+Home"))
        XCTAssertNil(action("Tab"))
        XCTAssertNil(action("shift+tab"))
        XCTAssertNil(action("up"))
        XCTAssertNil(action("cmd+up"))
        XCTAssertNil(action("space"))
        XCTAssertNil(action("["))
        XCTAssertNil(action("cmd+a"))
        XCTAssertNil(action("Escape"))
        XCTAssertNil(action("End"))
    }

    @MainActor
    func testHotkeyNames() {
        func hotkey(_ name: String) -> SystemAction? { SkydiveSession.hotkey(name).flatMap(SystemAction.from) }
        XCTAssertEqual(hotkey("home"), .home)
        XCTAssertEqual(hotkey("show_desktop"), .home)
        XCTAssertEqual(hotkey("mission_control"), .recents)
        XCTAssertEqual(hotkey("app_switcher"), .recents)
        XCTAssertEqual(hotkey("spotlight"), .spotlight)
        XCTAssertEqual(hotkey("back"), .back)
        XCTAssertEqual(hotkey("notification_center"), .notifications)
        XCTAssertEqual(hotkey("Control_Center"), .controls)
        XCTAssertEqual(hotkey("volume_up"), .volumeUp)
        XCTAssertNil(hotkey("select_all"))
        XCTAssertNil(SkydiveSession.hotkey("lock_screen"))
    }

    private func drag(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, paused: Bool = false) -> SystemAction? {
        SystemAction.from(dragFrom: CGPoint(x: x1, y: y1), to: CGPoint(x: x2, y: y2), paused: paused, width: 440, height: 956)
    }

    func testDragsFromTheBottomEdge() {
        XCTAssertEqual(drag(220, 948, 220, 400), .home)
        XCTAssertEqual(drag(220, 946, 220, 693), .home)
        XCTAssertEqual(drag(220, 948, 230, 700, paused: true), .recents)
        XCTAssertEqual(drag(220, 948, 220, 400, paused: true), .recents)
        XCTAssertNil(drag(220, 948, 220, 930))
        XCTAssertNil(drag(220, 948, 20, 800))
        XCTAssertNil(drag(220, 880, 220, 300))
    }

    func testDragsFromTheTopAndLeftEdges() {
        XCTAssertEqual(drag(100, 20, 100, 400), .notifications)
        XCTAssertEqual(drag(400, 20, 400, 400), .controls)
        XCTAssertNil(drag(100, 20, 100, 90))
        XCTAssertNil(drag(100, 120, 100, 600))
        XCTAssertEqual(drag(5, 500, 300, 520), .back)
        XCTAssertNil(drag(5, 500, 60, 500))
        XCTAssertNil(drag(60, 500, 400, 500))
        XCTAssertNil(drag(220, 500, 220, 200))
    }

    func testSwipesStartOnTheEdge() {
        XCTAssertEqual(SystemAction.back.swipe(width: 440, height: 956)?.first?.first, 0)
        XCTAssertEqual(SystemAction.controls.swipe(width: 440, height: 956)?.first?[1], 0)
        XCTAssertEqual(SystemAction.notifications.swipe(width: 440, height: 956)?.first?[1], 0)
        XCTAssertNil(SystemAction.home.swipe(width: 440, height: 956))
        XCTAssertNil(SystemAction.volumeUp.swipe(width: 440, height: 956))
    }
}
