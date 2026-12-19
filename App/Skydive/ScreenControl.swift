import Foundation

/// What sees the screen and touches it for a session: the XCTest runner, or the phone's own services.
protocol ScreenControl: AnyObject, Sendable {
    /// Shown when it stops answering mid-session.
    var lostMessage: String { get }
    func info() async throws -> RunnerClient.Info
    /// The current screen, scaled to the picture size, as BGRA rows.
    func frame() async throws -> RunnerClient.Frame
    /// As `frame()`, but nil for a picture `wanted` turns down, given when it was taken. It is asked
    /// before the costly part of reading the picture, where there is one.
    func frame(wanted: (Int64) -> Bool) async throws -> RunnerClient.Frame?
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
    func close()
}

extension ScreenControl {
    var holdsTouches: Bool { false }
    func touch(_ points: [[Double]], lift: Bool) async throws { throw RunnerClient.Failure.rejected("Not available here") }
    func pastes(_ text: String) -> Bool { false }
    func stayAwake() async throws {}

    func frame(wanted: (Int64) -> Bool) async throws -> RunnerClient.Frame? {
        let frame = try await frame()
        return wanted(frame.captureNs) ? frame : nil
    }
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

enum Control {
    /// Direct control when this phone is set up for it, else the runner.
    @MainActor
    static func pick() -> ScreenControl? {
        #if !targetEnvironment(simulator)
        if DirectControl.ready { return DirectControl() }
        #endif
        return RunnerClient.configured()
    }

    static var direct: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        return DirectControl.ready
        #endif
    }
}
