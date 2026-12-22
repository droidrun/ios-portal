import Foundation

/// What touches the screen for a session: the phone's own services, or on a Simulator the XCTest runner.
protocol ScreenControl: AnyObject, Sendable {
    /// Shown when it stops answering mid-session.
    var lostMessage: String { get }
    func info() async throws -> RunnerClient.Info
    /// Gets ready for an `info` that connects while the phone has no network.
    func prepareOffline() async throws
    /// One touch: down at the first point, through the rest, up at the last. Points are [x, y, seconds].
    func path(_ points: [[Double]]) async throws
    /// Whether a finger can stay down between calls. Without that a press is recorded and played back
    /// whole when it is released, so what a long press brings up never shows while it is held.
    var holdsTouches: Bool { get }
    /// Puts the finger down at the first point, or moves it there if it is down, takes it through the
    /// rest, and leaves it down unless `lift`.
    func touch(_ points: [[Double]], lift: Bool) async throws
    func type(_ text: String) async throws
    /// Whether `type` enters this text from the clipboard, where iOS may ask the user first, not with keys.
    func pastes(_ text: String) -> Bool
    func key(_ name: String, modifiers: [String]) async throws
    func home() async throws
    /// Does a system action its own way. False when it has none, which leaves the action to an edge swipe.
    func system(_ action: SystemAction) async throws -> Bool
    /// Counts as someone using the phone, so Auto-Lock doesn't end the session. Nothing on screen reacts.
    func stayAwake() async throws
    /// The turn was interrupted: input still being sent stops where it can, and the rest stays undone.
    func interrupted()
    func close()
}

extension ScreenControl {
    func prepareOffline() async throws {}
    var holdsTouches: Bool { false }
    func touch(_ points: [[Double]], lift: Bool) async throws { throw RunnerClient.Failure.rejected("Not available here") }
    func pastes(_ text: String) -> Bool { false }
    func stayAwake() async throws {}
    func interrupted() {}
}

/// A control that also sees the screen, in pictures it takes. Where there is none the user shares the
/// screen with the app as video.
protocol ScreenCamera: ScreenControl {
    /// The current screen, scaled to the picture size, as BGRA rows.
    func frame() async throws -> RunnerClient.Frame
}

extension RunnerClient: ScreenControl {
    var lostMessage: String { "Lost the control runner" }
    func system(_ action: SystemAction) async throws -> Bool {
        guard action == .home else { return false }
        try await home()
        return true
    }
    func close() {}
}

extension RunnerClient: ScreenCamera {}

enum Control {
    /// A phone is controlled through its own services once it is paired. A Simulator has no such services,
    /// so there the runner does it.
    @MainActor
    static func pick() -> ScreenControl? {
        #if targetEnvironment(simulator)
        return RunnerClient.configured()
        #else
        DirectControl.guardPairingFile()
        return DirectControl.ready ? DirectControl() : nil
        #endif
    }

    /// Whether this phone is set up to be controlled through its own services.
    static var direct: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        return DirectControl.ready
        #endif
    }

    /// What is still to do where nothing can control the screen yet.
    static var setUp: String {
        #if targetEnvironment(simulator)
        return "Start the control runner from your Mac"
        #else
        return PhonePairing.available ? "Not paired with this iPhone yet" : "Pair this iPhone from your Mac first"
        #endif
    }
}
