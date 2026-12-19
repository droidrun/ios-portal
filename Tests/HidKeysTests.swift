import XCTest
@testable import Skydive

final class HidKeysTests: XCTestCase {
    func testLettersDigitsAndShiftedSymbols() {
        XCTAssertEqual(HidKeys.stroke("a"), .init(usage: 0x04))
        XCTAssertEqual(HidKeys.stroke("Z"), .init(usage: 0x1D, shift: true))
        XCTAssertEqual(HidKeys.stroke("1"), .init(usage: 0x1E))
        XCTAssertEqual(HidKeys.stroke("0"), .init(usage: 0x27))
        XCTAssertEqual(HidKeys.stroke("?"), .init(usage: 0x38, shift: true))
        XCTAssertEqual(HidKeys.stroke("\n"), .init(usage: 0x28))
        XCTAssertEqual(HidKeys.stroke("\u{8}"), .init(usage: 0x2A))
    }

    func testTextWithoutAKeyIsRefusedWhole() {
        XCTAssertEqual(HidKeys.strokes("Hi 5!")?.count, 5)
        XCTAssertNil(HidKeys.strokes("héllo"))
        XCTAssertNil(HidKeys.strokes("ok 👍"))
    }

    func testChordsHoldModifiersBeforeTheKey() {
        XCTAssertEqual(HidKeys.chord("a", modifiers: ["cmd"]), [HidKeys.leftCmd, 0x04])
        XCTAssertEqual(HidKeys.chord("enter", modifiers: []), [0x28])
        XCTAssertEqual(HidKeys.chord("A", modifiers: ["cmd"]), [HidKeys.leftCmd, HidKeys.leftShift, 0x04])
        XCTAssertEqual(HidKeys.chord("z", modifiers: ["cmd", "shift"]), [HidKeys.leftCmd, HidKeys.leftShift, 0x1D])
        XCTAssertNil(HidKeys.chord("nosuchkey", modifiers: []))
        XCTAssertNil(HidKeys.chord("a", modifiers: ["hyper"]))
    }
}
