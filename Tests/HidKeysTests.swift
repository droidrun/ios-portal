import XCTest
@testable import Autopilot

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
        XCTAssertNil(HidKeys.strokes("Gəncə"))
        XCTAssertNil(HidKeys.strokes("привет"))
        XCTAssertNil(HidKeys.strokes("ok 👍"))
    }

    func testOptionTypesSymbolsAndLettersOffTheKeys() {
        XCTAssertEqual(HidKeys.strokes("ç"), [.init(usage: 0x06, option: true)])
        XCTAssertEqual(HidKeys.strokes("€"), [.init(usage: 0x1F, shift: true, option: true)])
        XCTAssertEqual(HidKeys.strokes("’"), [.init(usage: 0x30, shift: true, option: true)])
        XCTAssertEqual(HidKeys.strokes("…"), [.init(usage: 0x33, option: true)])
    }

    func testAnAccentedLetterIsTheAccentKeyThenTheLetter() {
        XCTAssertEqual(HidKeys.strokes("é"), [.init(usage: 0x08, option: true), .init(usage: 0x08)])
        XCTAssertEqual(HidKeys.strokes("Ü"), [.init(usage: 0x18, option: true), .init(usage: 0x18, shift: true)])
        XCTAssertEqual(HidKeys.strokes("à"), [.init(usage: 0x35, option: true), .init(usage: 0x04)])
        XCTAssertEqual(HidKeys.strokes("ñ"), [.init(usage: 0x11, option: true), .init(usage: 0x11)])
        // Typed the same whether it arrives as one code point or as a letter and a combining mark.
        XCTAssertEqual(HidKeys.strokes("e\u{301}"), HidKeys.strokes("é"))
        XCTAssertEqual(HidKeys.strokes("café")?.count, 5)
        // The US layout has no accent for these letters.
        XCTAssertNil(HidKeys.strokes("ś"))
        XCTAssertNil(HidKeys.strokes("ẽ"))
        XCTAssertNil(HidKeys.strokes("ş"))
    }

    func testChordsHoldModifiersBeforeTheKey() {
        XCTAssertEqual(HidKeys.chord("a", modifiers: ["cmd"]), [HidKeys.leftCmd, 0x04])
        XCTAssertEqual(HidKeys.chord("enter", modifiers: []), [0x28])
        XCTAssertEqual(HidKeys.chord("A", modifiers: ["cmd"]), [HidKeys.leftCmd, HidKeys.leftShift, 0x04])
        XCTAssertEqual(HidKeys.chord("ç", modifiers: []), [HidKeys.leftAlt, 0x06])
        XCTAssertEqual(HidKeys.chord("z", modifiers: ["cmd", "shift"]), [HidKeys.leftCmd, HidKeys.leftShift, 0x1D])
        XCTAssertNil(HidKeys.chord("nosuchkey", modifiers: []))
        XCTAssertNil(HidKeys.chord("a", modifiers: ["hyper"]))
    }
}
