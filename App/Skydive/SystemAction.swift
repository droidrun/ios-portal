import CoreGraphics

/// What a phone does with a button or an edge swipe rather than a key. ChatGPT is told it drives a Mac, so it
/// asks for these with Mac keys, Mac names, or a drag from a screen edge.
enum SystemAction: Equatable {
    case home, recents, back, spotlight, notifications, controls, volumeUp, volumeDown

    /// The action a key press stands for, or nil when it's an ordinary key.
    static func from(_ chord: KeyChord) -> SystemAction? {
        let bare = !chord.cmd && !chord.ctrl && !chord.alt && !chord.shift
        let cmdOnly = chord.cmd && !chord.ctrl && !chord.alt && !chord.shift
        let primaryOnly = chord.primary && !chord.alt && !chord.shift
        switch chord.key {
        case "go_home": return .home
        case "recents": return .recents
        case "back": return .back
        case "spotlight": return .spotlight
        case "notification_center": return .notifications
        case "control_center": return .controls
        case "volume_up": return .volumeUp
        case "volume_down": return .volumeDown
        // A Mac keyboard has no Home key, so the name means the home screen.
        case "home": return bare ? .home : nil
        // Hide, quit and minimise all leave the app.
        case "h", "q", "m": return cmdOnly ? .home : nil
        case "tab": return cmdOnly || (chord.alt && !chord.primary && !chord.shift) ? .recents : nil
        // Mission Control.
        case "up": return chord.ctrl && !chord.cmd && !chord.alt && !chord.shift ? .recents : nil
        case "space": return primaryOnly ? .spotlight : nil
        case "[": return primaryOnly ? .back : nil
        default: return nil
        }
    }

    /// Whether a drag that starts here may turn out to be a system gesture, which is only known once it ends.
    static func startsAtEdge(_ start: CGPoint, width: Double, height: Double) -> Bool {
        start.y >= height * 0.96 || start.y <= height * 0.05 || start.x <= width * 0.04
    }

    /// The system gesture a drag from a screen edge stands for, in screen points. `paused` says the finger
    /// was held still on purpose before it lifted.
    static func from(dragFrom start: CGPoint, to end: CGPoint, paused: Bool, width: Double, height: Double) -> SystemAction? {
        let dx = end.x - start.x, dy = end.y - start.y
        if start.y >= height * 0.96, -dy >= height * 0.08, abs(dx) < -dy {
            // Lifting straight away goes home; pausing first stops at the app switcher.
            return paused ? .recents : .home
        }
        if start.y <= height * 0.05, dy >= height * 0.15, abs(dx) < dy {
            return start.x > width * 0.66 ? .controls : .notifications
        }
        if start.x <= width * 0.04, dx >= width * 0.25, abs(dy) < dx { return .back }
        return nil
    }

    /// The edge swipe that does it, as [x, y, seconds] points, for the actions that are swipes.
    func swipe(width w: Double, height h: Double) -> [[Double]]? {
        switch self {
        // From the very edge: a point in, the phone often takes it for a touch on the page.
        case .back: return [[0, h * 0.5, 0], [w * 0.35, h * 0.5, 0.12], [w * 0.75, h * 0.5, 0.25]]
        case .recents: return [[w / 2, h - 2, 0], [w / 2, h * 0.75, 0.25], [w / 2, h * 0.6, 0.5], [w / 2, h * 0.6, 1.1]]
        case .notifications: return [[w * 0.2, 0, 0], [w * 0.2, h * 0.3, 0.12], [w * 0.2, h * 0.55, 0.25]]
        case .controls: return [[w * 0.88, 0, 0], [w * 0.88, h * 0.3, 0.12], [w * 0.88, h * 0.55, 0.25]]
        case .home, .spotlight, .volumeUp, .volumeDown: return nil
        }
    }
}
