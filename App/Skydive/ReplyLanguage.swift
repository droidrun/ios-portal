import Foundation
import NaturalLanguage

/// Which language a reply is read in.
enum ReplyLanguage {
    private static let sure = 0.5
    /// Short plain text is easy to misjudge ("Hi" reads as Catalan at 0.8), so only a firm guess turns it
    /// away from English.
    private static let firm = 0.9

    static func detect(_ text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        let guesses = recognizer.languageHypotheses(withMaximum: 3)
            .filter { $0.key != .undetermined }
            .map { ($0.key.rawValue, $0.value) }
        return pick(guesses, text: text)
    }

    /// The most likely language when the guess is confident; plain ASCII text is otherwise read as English.
    static func pick(_ guesses: [(String, Double)], text: String) -> String? {
        let ascii = text.unicodeScalars.allSatisfy(\.isASCII)
        if let best = guesses.max(by: { $0.1 < $1.1 }), best.1 >= (ascii ? firm : sure) { return best.0 }
        return ascii ? "en" : nil
    }

    /// Phonon reads English written without accented letters.
    static func forPhonon(_ language: String?, _ text: String) -> Bool {
        language == "en" && !text.unicodeScalars.contains { !$0.isASCII && CharacterSet.letters.contains($0) }
    }

    /// The system voice's tag for a recognized language.
    static func voiceTag(_ language: String) -> String {
        switch language {
        case "en": "en-US"
        case "zh-Hans": "zh-CN"
        case "zh-Hant": "zh-TW"
        default: language
        }
    }
}
