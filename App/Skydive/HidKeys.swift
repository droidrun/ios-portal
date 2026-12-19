import Foundation

/// Keys on the HID keyboard page (0x07), US layout, as the direct backend presses them.
enum HidKeys {
    struct Stroke: Equatable {
        var usage: UInt16
        var shift = false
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

    /// The keystroke that types `c`, or nil when the US layout has no key for it.
    static func stroke(_ c: Character) -> Stroke? {
        if c == "\r\n" { return Stroke(usage: 0x28) }
        if let u = plain[c] { return Stroke(usage: u) }
        if let base = shifted[c], let u = plain[base] { return Stroke(usage: u, shift: true) }
        if c.isASCII, c.isUppercase, let u = plain[Character(c.lowercased())] { return Stroke(usage: u, shift: true) }
        return nil
    }

    /// The keystrokes that type `text`, or nil when some character has no key.
    static func strokes(_ text: String) -> [Stroke]? {
        var out: [Stroke] = []
        for c in text {
            guard let s = stroke(c) else { return nil }
            out.append(s)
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
        if key.shift && !held.contains(leftShift) { held.append(leftShift) }
        return held + [key.usage]
    }
}
