import Foundation

/// What sees the screen and touches it for a session: the XCTest runner, or the phone's own services.
protocol ScreenControl: AnyObject, Sendable {
    /// Shown when it stops answering mid-session.
    var lostMessage: String { get }
    func info() async throws -> RunnerClient.Info
    /// The current screen, scaled to the picture size, as BGRA rows.
    func frame() async throws -> RunnerClient.Frame
    /// One touch: down at the first point, through the rest, up at the last. Points are [x, y, seconds].
    func path(_ points: [[Double]]) async throws
    func type(_ text: String) async throws
    func key(_ name: String, modifiers: [String]) async throws
    func home() async throws
    /// Does a system action its own way. False when it has none, which leaves the action to an edge swipe.
    func system(_ action: SystemAction) async throws -> Bool
    /// Counts as someone using the phone, so Auto-Lock doesn't end the session. Nothing on screen reacts.
    func stayAwake() async throws
    func close()
}

extension ScreenControl {
    func stayAwake() async throws {}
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
