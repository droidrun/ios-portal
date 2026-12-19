import Foundation

/// A key with modifiers, normalised from the many spellings a desktop model may use.
struct KeyChord: Equatable, CustomStringConvertible {
    var key: String
    var cmd = false
    var ctrl = false
    var alt = false
    var shift = false

    /// Command and Control mean the same thing on a phone.
    var primary: Bool { cmd || ctrl }
    var plain: Bool { !cmd && !ctrl && !alt }

    /// The text this key types on a US layout, or nil when it isn't a printable key.
    var typed: String? {
        guard plain, key.count == 1, let c = key.first, !c.isWhitespace,
              !c.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { return nil }
        return shift ? (Self.shifted[c].map(String.init) ?? c.uppercased()) : String(c)
    }

    var description: String { "KeyChord(key=\(key), cmd=\(cmd), ctrl=\(ctrl), alt=\(alt), shift=\(shift))" }

    private static let aliases: [String: String] = [
        "return": "enter", "kp_enter": "enter", "numpadenter": "enter", "\n": "enter",
        "back_space": "backspace", "bksp": "backspace", "delete": "backspace", "del": "backspace",
        "forwarddelete": "forward_delete", "fwd_delete": "forward_delete", "deleteforward": "forward_delete",
        "esc": "escape",
        "arrowup": "up", "arrow_up": "up", "uparrow": "up",
        "arrowdown": "down", "arrow_down": "down", "downarrow": "down",
        "arrowleft": "left", "arrow_left": "left", "leftarrow": "left",
        "arrowright": "right", "arrow_right": "right", "rightarrow": "right",
        "pageup": "page_up", "prior": "page_up", "pgup": "page_up",
        "pagedown": "page_down", "next": "page_down", "pgdn": "page_down",
        " ": "space", "spacebar": "space", "\t": "tab",
        "browser_back": "back", "go_back": "back",
        "app_switch": "recents", "overview": "recents", "mission_control": "recents", "missioncontrol": "recents",
        "launchpad": "go_home", "home_screen": "go_home",
        "volumeup": "volume_up", "audiovolumeup": "volume_up", "volumedown": "volume_down", "audiovolumedown": "volume_down",
    ]

    private static let shifted: [Character: Character] = {
        let pairs = Array("1!2@3#4$5%6^7&8*9(0)-_=+[{]}\\|;:'\",<.>/?`~")
        var map: [Character: Character] = [:]
        for i in stride(from: 0, to: pairs.count, by: 2) { map[pairs[i]] = pairs[i + 1] }
        return map
    }()

    private static let modifiers: [String: Character] = [
        "cmd": "c", "command": "c", "meta": "c", "super": "c", "win": "c", "⌘": "c", "os": "c",
        "ctrl": "t", "control": "t", "⌃": "t",
        "alt": "a", "option": "a", "opt": "a", "⌥": "a",
        "shift": "s", "⇧": "s",
        "fn": "-",
    ]

    /// Splits "ctrl-shift-z" and "cmd++" on a + or - that has a character on both sides.
    private static func split(_ part: String) -> [String] {
        let chars = Array(part)
        var out: [String] = []
        var current = ""
        for (i, c) in chars.enumerated() {
            if (c == "+" || c == "-") && i > 0 && i < chars.count - 1 {
                out.append(current)
                current = ""
            } else {
                current.append(c)
            }
        }
        out.append(current)
        return out.filter { !$0.isEmpty }
    }

    /// Accepts "cmd+a", ["Meta", "A"], "Return", "ctrl-shift-z". Nil when no key remains.
    static func parse(_ parts: [String]) -> KeyChord? {
        let tokens = parts.flatMap { $0.count > 1 ? split($0) : [$0] }
        var chord = KeyChord(key: "")
        var fn = false
        var key: String?
        var capital = false
        for raw in tokens {
            let blank = raw.allSatisfy(\.isWhitespace)
            let token = blank ? raw : raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            switch modifiers[token] {
            case "c": chord.cmd = true
            case "t": chord.ctrl = true
            case "a": chord.alt = true
            case "s": chord.shift = true
            case "-": fn = true
            default:
                key = aliases[token] ?? token
                capital = raw.count == 1 && raw.first!.isUppercase
            }
        }
        // A capital letter on its own means Shift; with Cmd, Ctrl or Alt it's just the letter key.
        if capital && !chord.cmd && !chord.ctrl && !chord.alt { chord.shift = true }
        if fn && key == "backspace" { key = "forward_delete" }
        guard let key else { return nil }
        chord.key = key
        return chord
    }
}
