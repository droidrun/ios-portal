@testable import Autopilot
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

    private func reading(_ text: String, _ guesses: [String: [(String, Double)]]) -> ReplyLanguage.Reading {
        ReplyLanguage.reading(text) { guesses[$0] ?? [] }
    }

    func testPhononReadsOnlyEnglish() {
        XCTAssertEqual(reading("Opening Settings", [:]), .init(language: "en", phonon: "Opening Settings"))
        XCTAssertEqual(reading("Abre el reloj", ["Abre el reloj": [("es", 0.95)]]), .init(language: "es", phonon: nil))
        XCTAssertEqual(reading("Привет", ["Привет": [("ru", 0.4)]]), .init(language: nil, phonon: nil))
    }

    func testPunctuationSaysNothingAboutTheLanguage() {
        XCTAssertEqual(ReplyLanguage.pick([("ca", 0.8)], text: "I’m on it…"), "en")
    }

    func testAWordOrTwoOfAnotherLanguageKeepsPhonon() {
        let text = "I opened Bakı Kart for you"
        XCTAssertEqual(reading(text, [text: [("en", 0.7)]]), .init(language: "en", phonon: "I opened Baki Kart for you"))
        // Even when the whole reply is hard to place, as long as the rest is clearly English.
        let short = "Opening Səbail now"
        XCTAssertEqual(
            reading(short, [short: [("az", 0.6)], "Opening now": [("en", 0.8)]]),
            .init(language: "en", phonon: "Opening Sabail now"))
    }

    func testAReplyInAnotherLanguageKeepsItsOwnVoice() {
        let turkish = "Tamam, açıyorum"
        XCTAssertEqual(
            reading(turkish, [turkish: [("tr", 0.9)], "Tamam,": [("id", 0.4)]]), .init(language: "tr", phonon: nil))
        let french = "Voilà, c’est déjà prêt"
        XCTAssertEqual(reading(french, [french: [("fr", 0.99)], "c’est": [("fr", 0.7)]]), .init(language: "fr", phonon: nil))
        // More foreign words than a name or two.
        let mixed = "Gələn həftə görüşərik my friend"
        XCTAssertEqual(reading(mixed, [mixed: [("az", 0.8)], "my friend": [("en", 0.9)]]), .init(language: "az", phonon: nil))
    }

    func testPlainLetters() {
        XCTAssertEqual(ReplyLanguage.plain("Əliağa Vahid, İçərişəhər"), "Aliaga Vahid, Icarisahar")
        XCTAssertEqual(ReplyLanguage.plain("Café Straße — œuvre"), "Cafe Strasse — oeuvre")
        XCTAssertEqual(ReplyLanguage.plain("Привет"), "Privet")
    }

    func testRealGuesses() {
        XCTAssertEqual(ReplyLanguage.reading("I opened Bakı Kart for you").phonon, "I opened Baki Kart for you")
        XCTAssertNil(ReplyLanguage.reading("Tamam, şimdi açıyorum").phonon)
    }

    func testVoiceTags() {
        XCTAssertEqual(ReplyLanguage.voiceTag("en"), "en-US")
        XCTAssertEqual(ReplyLanguage.voiceTag("zh-Hans"), "zh-CN")
        XCTAssertEqual(ReplyLanguage.voiceTag("es"), "es")
    }
}
