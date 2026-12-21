@testable import Autopilot
import XCTest

final class KeyChordTests: XCTestCase {
    private func parse(_ parts: String...) -> KeyChord? { KeyChord.parse(parts) }

    func testReadsDesktopSpellings() {
        XCTAssertEqual(parse("Return"), KeyChord(key: "enter"))
        XCTAssertEqual(parse("cmd+a"), KeyChord(key: "a", cmd: true))
        XCTAssertEqual(parse("Meta", "Shift", "Z"), KeyChord(key: "z", cmd: true, shift: true))
        XCTAssertEqual(parse("option+ArrowLeft"), KeyChord(key: "left", alt: true))
        XCTAssertEqual(parse("Delete"), KeyChord(key: "backspace"))
        XCTAssertEqual(parse("fn+delete"), KeyChord(key: "forward_delete"))
        XCTAssertEqual(parse("ctrl-esc"), KeyChord(key: "escape", ctrl: true))
        XCTAssertEqual(parse("PageDown"), KeyChord(key: "page_down"))
    }

    func testPrintableKeysTypeWhatAKeyboardWould() {
        XCTAssertEqual(parse(".")?.typed, ".")
        XCTAssertEqual(parse("@")?.typed, "@")
        XCTAssertEqual(parse("shift+1")?.typed, "!")
        XCTAssertEqual(parse("Shift", "/")?.typed, "?")
        XCTAssertEqual(parse("shift+a")?.typed, "A")
        XCTAssertEqual(parse("A")?.typed, "A")
        XCTAssertEqual(parse("a")?.typed, "a")
        XCTAssertEqual(parse("cmd+A"), KeyChord(key: "a", cmd: true))
        XCTAssertEqual(parse("shift+'")?.typed, "\"")
        XCTAssertNil(parse("cmd+a")?.typed)
        XCTAssertNil(parse("enter")?.typed)
        XCTAssertNil(parse(" ")?.typed)
    }

    func testSeparatorsCanBeTheKey() {
        XCTAssertEqual(parse("cmd+-"), KeyChord(key: "-", cmd: true))
        XCTAssertEqual(parse("cmd++"), KeyChord(key: "+", cmd: true))
        XCTAssertEqual(parse("="), KeyChord(key: "="))
        XCTAssertEqual(parse("+"), KeyChord(key: "+"))
        XCTAssertEqual(parse("ctrl-shift-z"), KeyChord(key: "z", ctrl: true, shift: true))
    }

    func testModifiersAloneAreNoKey() {
        XCTAssertNil(parse("shift"))
        XCTAssertNil(KeyChord.parse([]))
    }
}
