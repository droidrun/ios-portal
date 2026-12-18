@testable import Skydive
import XCTest

final class ReplyLanguageTests: XCTestCase {
    func testConfidentGuessWins() {
        XCTAssertEqual(ReplyLanguage.pick([("ja", 0.3), ("ko", 0.9)], text: "안녕하세요"), "ko")
    }

    func testUnsureGuessOnAsciiIsEnglish() {
        XCTAssertEqual(ReplyLanguage.pick([("de", 0.4)], text: "Done"), "en")
        XCTAssertEqual(ReplyLanguage.pick([], text: "Done"), "en")
    }

    func testOnlyAFirmGuessTurnsPlainTextAwayFromEnglish() {
        XCTAssertEqual(ReplyLanguage.pick([("es", 0.9)], text: "Abre el reloj"), "es")
        XCTAssertEqual(ReplyLanguage.pick([("de", 0.7)], text: "Bald fertig"), "en")
        XCTAssertEqual(ReplyLanguage.pick([("ca", 0.8)], text: "Hi"), "en")
        XCTAssertEqual(ReplyLanguage.detect("Hi"), "en")
        XCTAssertEqual(ReplyLanguage.detect("Abre el reloj"), "es")
    }

    func testUnsureGuessOnOtherTextKeepsTheDefault() {
        XCTAssertNil(ReplyLanguage.pick([("ru", 0.4)], text: "Привет"))
    }

    func testPhononReadsOnlyEnglish() {
        XCTAssertTrue(ReplyLanguage.forPhonon("en", "Opening Settings"))
        XCTAssertFalse(ReplyLanguage.forPhonon("es", "Abre el reloj"))
        XCTAssertFalse(ReplyLanguage.forPhonon("en", "Café is open"))
        XCTAssertFalse(ReplyLanguage.forPhonon(nil, "Привет"))
    }

    func testVoiceTags() {
        XCTAssertEqual(ReplyLanguage.voiceTag("en"), "en-US")
        XCTAssertEqual(ReplyLanguage.voiceTag("zh-Hans"), "zh-CN")
        XCTAssertEqual(ReplyLanguage.voiceTag("es"), "es")
    }
}
