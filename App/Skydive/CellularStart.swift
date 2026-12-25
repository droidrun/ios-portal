import AppIntents
import UIKit

/// Connects to the phone's control services on cellular. They refuse connections that come over it, and iOS
/// counts the app's VPN as whatever network the phone is on, so Cellular Data has to be off for that moment.
/// Only a shortcut can switch it: the one the user adds turns it off, runs `ConnectAutopilot`, which waits here
/// until the app has connected, and turns it back on.
@MainActor
final class CellularStart {
    /// The shortcut didn't run: it isn't there, or the user stopped it.
    struct NotRun: LocalizedError {
        var errorDescription: String? { "The \(CellularStart.shortcut) shortcut didn't run" }
    }

    static let shared = CellularStart()
    /// What the user names the shortcut.
    nonisolated static let shortcut = "Autopilot"

    private let limit: Duration
    private let grace: Duration
    private let defaults: UserDefaults
    private let open: (URL) async -> Bool
    /// The app, until Cellular Data is off (true) or the shortcut turns out not to run.
    private var app: CheckedContinuation<Bool, Never>?
    /// The shortcut, while the app connects.
    private var waiting: CheckedContinuation<Void, Never>?
    /// The user has left the app since the shortcut was asked for.
    private var left = false
    private var givingUp: Task<Void, Never>?
    private var watching: [NSObjectProtocol] = []

    /// `limit` is how long the shortcut waits, under the 30 seconds iOS gives an action. `grace` is how long
    /// after the user comes back to the app the shortcut may still turn up.
    init(limit: Duration = .seconds(25), grace: Duration = .seconds(5), defaults: UserDefaults = .standard,
         open: @escaping (URL) async -> Bool = { await UIApplication.shared.open($0) }) {
        self.limit = limit
        self.grace = grace
        self.defaults = defaults
        self.open = open
        let center = NotificationCenter.default
        watching = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.wentAway() }
            },
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.cameBack() }
            },
        ]
    }

    deinit { watching.forEach(NotificationCenter.default.removeObserver) }

    /// The shortcut has run before, so it is there.
    private(set) var known: Bool {
        get { defaults.bool(forKey: "cellularShortcut") }
        set { defaults.set(newValue, forKey: "cellularShortcut") }
    }

    /// Runs the shortcut, and `connect` once it has turned Cellular Data off. The shortcut goes on, and turns it
    /// back on, however this ends.
    func run<T>(_ connect: () async throws -> T) async throws -> T {
        defer { release() }
        guard await dataOff() else {
            try Task.checkCancellation()
            known = false
            throw NotRun()
        }
        return try await connect()
    }

    private func dataOff() async -> Bool {
        left = false
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                app = c
                Task {
                    let url = URL(string: "shortcuts://run-shortcut?name=\(Self.shortcut)")
                    let opened = if let url { await open(url) } else { false }
                    if !opened { answer(false) }
                }
            }
        } onCancel: {
            onMain { self.answer(false) }
        }
    }

    /// False when the app isn't waiting for it.
    @discardableResult
    private func answer(_ off: Bool) -> Bool {
        givingUp?.cancel()
        givingUp = nil
        guard let app else { return false }
        self.app = nil
        app.resume(returning: off)
        return true
    }

    private func release() {
        waiting?.resume()
        waiting = nil
    }

    func wentAway() {
        left = true
        givingUp?.cancel()
    }

    func cameBack() {
        guard left, app != nil else { return }
        givingUp = Task {
            try? await Task.sleep(for: grace)
            if !Task.isCancelled { answer(false) }
        }
    }

    /// Called by the shortcut with Cellular Data off. Returns once the app no longer needs it off.
    func dataIsOff() async {
        known = true
        guard answer(true) else { return }
        let late = Task {
            try? await Task.sleep(for: limit)
            if !Task.isCancelled { release() }
        }
        await withCheckedContinuation { waiting = $0 }
        late.cancel()
    }
}

/// The action between the two that switch Cellular Data in the user's shortcut.
struct ConnectAutopilot: AppIntent {
    static let title: LocalizedStringResource = "Connect Autopilot"
    /// App Store Connect refuses a build whose description says "iPhone".
    static let description = IntentDescription("Lets Autopilot connect while Cellular Data is off. Put it after an action that turns Cellular Data off and before one that turns it back on.")
    static let openAppWhenRun = true

    /// Never fails: a failed action ends the shortcut, which would leave Cellular Data off.
    @MainActor
    func perform() async -> some IntentResult {
        await CellularStart.shared.dataIsOff()
        return .result()
    }
}
