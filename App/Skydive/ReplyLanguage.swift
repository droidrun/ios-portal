import Foundation
import NaturalLanguage

/// Which language a reply is read in.
enum ReplyLanguage {
    private static let sure = 0.5
    /// Short plain text is easy to misjudge ("Hi" reads as Catalan at 0.8), so only a firm guess turns it
    /// away from English.
    private static let firm = 0.9

    /// How many words of another language an otherwise English reply may hold.
    private static let fewWords = 2

    /// How a reply is read: by Phonon as `phonon` when set, else by the system voice in `language`.
    struct Reading: Equatable {
        let language: String?
        let phonon: String?
    }

    static func detect(_ text: String) -> String? { pick(guesses(text), text: text) }

    static func guesses(_ text: String) -> [(String, Double)] {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        return recognizer.languageHypotheses(withMaximum: 3)
            .filter { $0.key != .undetermined }
            .map { ($0.key.rawValue, $0.value) }
    }

    /// The most likely language when the guess is confident; text in plain letters is otherwise read as English.
    static func pick(_ guesses: [(String, Double)], text: String) -> String? {
        let plain = !hasOtherLetters(text)
        if let best = guesses.max(by: { $0.1 < $1.1 }), best.1 >= (plain ? firm : sure) { return best.0 }
        return plain ? "en" : nil
    }

    /// Phonon reads English in plain letters. A reply that is English apart from a word or two still goes
    /// to it, with those words written plainly, so one name doesn't change the voice of the whole reply.
    static func reading(_ text: String, guesses: (String) -> [(String, Double)] = ReplyLanguage.guesses) -> Reading {
        let language = pick(guesses(text), text: text)
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let other = words.filter(hasOtherLetters)
        if other.isEmpty { return Reading(language: language, phonon: language == "en" ? text : nil) }
        if language != "en" {
            let rest = words.filter { !hasOtherLetters($0) }
            let best = guesses(rest.joined(separator: " ")).max { $0.1 < $1.1 }
            guard other.count <= fewWords, other.count <= rest.count, let best, best.0 == "en", best.1 >= sure else {
                return Reading(language: language, phonon: nil)
            }
        }
        return Reading(language: "en", phonon: plain(text))
    }

    /// `text` with every letter written as a plain English one, or nil when a letter has no such form.
    static func plain(_ text: String) -> String? {
        var s = text
        for (from, to) in folds { s = s.replacingOccurrences(of: from, with: to) }
        s = s.applyingTransform(.toLatin, reverse: false) ?? s
        s = s.applyingTransform(.stripDiacritics, reverse: false) ?? s
        return hasOtherLetters(s) ? nil : s
    }

    /// Letters that stripping accents leaves as they are.
    private static let folds = [
        ("ə", "a"), ("Ə", "A"), ("ı", "i"), ("ø", "o"), ("Ø", "O"), ("ß", "ss"), ("æ", "ae"), ("Æ", "Ae"),
        ("œ", "oe"), ("Œ", "Oe"), ("đ", "d"), ("Đ", "D"), ("ł", "l"), ("Ł", "L"), ("þ", "th"), ("Þ", "Th"),
    ]

    private static func hasOtherLetters(_ text: String) -> Bool {
        text.unicodeScalars.contains { !$0.isASCII && CharacterSet.letters.contains($0) }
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
