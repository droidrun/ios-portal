import Foundation

/// What touches the screen for a session: the XCTest runner, or the phone's own services.
protocol ScreenControl: AnyObject, Sendable {
    /// Shown when it stops answering mid-session.
    var lostMessage: String { get }
    func info() async throws -> RunnerClient.Info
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
    /// A runner the app started is stopped with the session; one started from a Mac stays for the next.
    func close() {
        #if !targetEnvironment(simulator)
        OwnRunner.stop(self)
        #endif
    }
}

extension RunnerClient: ScreenCamera {}

enum Control {
    /// Direct control when this phone is set up for it, else the runner, started here if the phone can.
    @MainActor
    static func pick() async throws -> ScreenControl? {
        #if !targetEnvironment(simulator)
        // Both ways of controlling a paired phone use the pairing file.
        DirectControl.guardPairingFile()
        if direct { return DirectControl() }
        if OwnRunner.ready { return try await OwnRunner.client() }
        #endif
        return RunnerClient.configured()
    }

    static var direct: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        return DirectControl.ready && !usesRunner
        #endif
    }

    /// Whether the app starts the runner itself when a session begins.
    static var ownRunner: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        return !direct && OwnRunner.ready
        #endif
    }

    /// Development switch: launched with SKYDIVE_USE_RUNNER=1, a phone that could be controlled directly
    /// uses the runner.
    private static let usesRunner: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.environment["SKYDIVE_USE_RUNNER"] == "1"
        #else
        return false
        #endif
    }()
}
