import Foundation

/// Keys on the HID keyboard page (0x07), US layout with its Option combinations, as the direct backend
/// presses them.
enum HidKeys {
    struct Stroke: Equatable {
        var usage: UInt16
        var shift = false
        var option = false
    }

    static let leftCtrl: UInt16 = 0xE0
    static let leftShift: UInt16 = 0xE1
    static let leftAlt: UInt16 = 0xE2
    static let leftCmd: UInt16 = 0xE3

    /// Buttons on the consumer page.
    static let buttonPage: UInt16 = 0x0C
    static let homeButton: UInt16 = 0x40
    static let volumeUpButton: UInt16 = 0xE9
    static let volumeDownButton: UInt16 = 0xEA

    static let named: [String: UInt16] = {
        var keys: [String: UInt16] = [
            "enter": 0x28, "escape": 0x29, "backspace": 0x2A, "tab": 0x2B, "space": 0x2C,
            "forward_delete": 0x4C, "right": 0x4F, "left": 0x50, "down": 0x51, "up": 0x52,
            "home": 0x4A, "end": 0x4D, "page_up": 0x4B, "page_down": 0x4E,
        ]
        for n in 1...12 { keys["f\(n)"] = 0x3A + UInt16(n - 1) }
        return keys
    }()

    private static let plain: [Character: UInt16] = {
        var keys: [Character: UInt16] = [
            "\n": 0x28, "\t": 0x2B, "\u{8}": 0x2A, " ": 0x2C,
            "-": 0x2D, "=": 0x2E, "[": 0x2F, "]": 0x30, "\\": 0x31, ";": 0x33, "'": 0x34, "`": 0x35,
            ",": 0x36, ".": 0x37, "/": 0x38, "0": 0x27,
        ]
        for (i, c) in "abcdefghijklmnopqrstuvwxyz".enumerated() { keys[c] = 0x04 + UInt16(i) }
        for (i, c) in "123456789".enumerated() { keys[c] = 0x1E + UInt16(i) }
        return keys
    }()

    private static let shifted: [Character: Character] = [
        "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0",
        "_": "-", "+": "=", "{": "[", "}": "]", "|": "\\", ":": ";", "\"": "'", "~": "`", "<": ",", ">": ".", "?": "/",
    ]

    /// What Option turns a key into, by the character the key types without it.
    private static let option: [Character: Character] = [
        "å": "a", "ç": "c", "ß": "s", "ø": "o", "æ": "'", "œ": "q", "µ": "m", "π": "p", "©": "g", "®": "r",
        "¡": "1", "™": "2", "£": "3", "¢": "4", "∞": "5", "§": "6", "¶": "7", "•": "8", "ª": "9", "º": "0",
        "¥": "y", "–": "-", "≠": "=", "“": "[", "‘": "]", "«": "\\", "…": ";", "≤": ",", "≥": ".", "÷": "/",
        "\u{A0}": " ",
    ]

    /// The same with Shift held too.
    private static let shiftedOption: [Character: Character] = [
        "Å": "a", "Ç": "c", "Ø": "o", "Æ": "'", "Œ": "q", "ı": "b", "€": "2", "°": "8", "¿": "/",
        "—": "-", "±": "=", "”": "[", "’": "]", "»": "\\",
    ]

    /// Accents by their combining mark: the key Option turns into the accent, and the letters it goes on.
    private static let accents: [UInt32: (key: Character, on: String)] = [
        0x300: ("`", "aeiou"), 0x301: ("e", "aeiou"), 0x302: ("i", "aeiou"), 0x303: ("n", "ano"), 0x308: ("u", "aeiouy"),
    ]

    /// The keystroke that types `c`, or nil when the US layout has no single key for it.
    static func stroke(_ c: Character) -> Stroke? {
        if c == "\r\n" { return Stroke(usage: 0x28) }
        if let u = plain[c] { return Stroke(usage: u) }
        if let base = shifted[c], let u = plain[base] { return Stroke(usage: u, shift: true) }
        if c.isASCII, c.isUppercase, let u = plain[Character(c.lowercased())] { return Stroke(usage: u, shift: true) }
        if let base = option[c], let u = plain[base] { return Stroke(usage: u, option: true) }
        if let base = shiftedOption[c], let u = plain[base] { return Stroke(usage: u, shift: true, option: true) }
        return nil
    }

    /// The keystrokes that type `c`: one, or for an accented letter the accent's key and then the letter.
    static func strokes(_ c: Character) -> [Stroke]? {
        if let s = stroke(c) { return [s] }
        let parts = Array(String(c).decomposedStringWithCanonicalMapping.unicodeScalars)
        guard parts.count == 2, let accent = accents[parts[1].value], let key = plain[accent.key] else { return nil }
        let letter = Character(parts[0])
        guard accent.on.contains(letter.lowercased()), let s = stroke(letter) else { return nil }
        return [Stroke(usage: key, option: true), s]
    }

    /// The keystrokes that type `text`, or nil when some character has no key.
    static func strokes(_ text: String) -> [Stroke]? {
        var out: [Stroke] = []
        for c in text {
            guard let s = strokes(c) else { return nil }
            out += s
        }
        return out
    }

    /// A named key or a single character, with the runner's modifier names, as usages held in order.
    static func chord(_ name: String, modifiers: [String]) -> [UInt16]? {
        let key: Stroke
        if let u = named[name] {
            key = Stroke(usage: u)
        } else if name.count == 1, let s = stroke(Character(name)) {
            key = s
        } else {
            return nil
        }
        var held: [UInt16] = []
        for m in modifiers {
            switch m {
            case "cmd": held.append(leftCmd)
            case "ctrl": held.append(leftCtrl)
            case "alt": held.append(leftAlt)
            case "shift": held.append(leftShift)
            default: return nil
            }
        }
        if key.option && !held.contains(leftAlt) { held.append(leftAlt) }
        if key.shift && !held.contains(leftShift) { held.append(leftShift) }
        return held + [key.usage]
    }
}
