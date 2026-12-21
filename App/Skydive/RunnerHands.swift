import Foundation

/// The phone as the session sees it, driven through the runner or the phone's own services. Sizes and points are in screen points.
@MainActor
final class RunnerHands: SkydiveDevice {
    private let client: ScreenControl
    private(set) var width: Int
    private(set) var height: Int
    var onBanner: (String) -> Void = { _ in }
    /// Control stopped answering.
    var onLost: () -> Void = {}

    private var turn = 0
    /// A press. Where a finger can stay down it is `live`: on the screen now, with `points` holding where
    /// it is. Elsewhere, and from a screen edge, it is recorded and played back whole on release.
    private var held: (startNs: Int64, points: [[Double]], pausedMs: Int64, live: Bool)?
    /// The last change to a live press, so the next one follows it.
    private var lastTouch: Task<Void, Never>?
    /// Whether a live press was sent to the screen and not lifted since.
    private var down = false
    /// A paste on its way: its text is on the clipboard and not yet in the app, where an interruption stops it.
    private var pasting: Task<Void, Never>?

    init(client: ScreenControl, width: Double, height: Double) {
        self.client = client
        self.width = Int(width.rounded())
        self.height = Int(height.rounded())
    }

    func resize(width: Double, height: Double) {
        self.width = Int(width.rounded())
        self.height = Int(height.rounded())
    }

    func canControl() -> Bool { true }

    func banner(_ text: String) { onBanner(text) }

    func interrupted() {
        turn += 1
        pasting?.cancel()
        client.interrupted()
        touchCancel()
    }

    func tap(_ x: Float, _ y: Float, holdMs: Int64, done: @escaping (Outcome) -> Void) {
        run(done) { try await $0.path([[Double(x), Double(y), 0], [Double(x), Double(y), Double(holdMs) / 1000]]) }
    }

    func touchDown(_ x: Float, _ y: Float, done: @escaping (Outcome) -> Void) {
        let at = [Double(x), Double(y), 0]
        // A drag from an edge may be a system gesture, which is only known when it ends.
        let live = client.holdsTouches
            && !SystemAction.startsAtEdge(CGPoint(x: at[0], y: at[1]), width: Double(width), height: Double(height))
        held = (uptimeNs(), [at], 0, live)
        guard live else { return done(.done) }
        let mine = turn
        touch([at], lift: false) { [self] outcome in
            // After an interruption `held` is no longer this press, and may be the next one.
            if outcome != .done, turn == mine { held = nil }
            done(outcome)
        }
    }

    func touchMove(_ x: Float, _ y: Float, done: @escaping (Outcome) -> Void) {
        guard let h = held, let last = h.points.last else { return done(.refused) }
        guard h.live else {
            held = (h.startNs, h.points + [[Double(x), Double(y), seconds(since: h.startNs)]], h.pausedMs, false)
            return done(.done)
        }
        let to = [Double(x), Double(y), min(max(hypot(Double(x) - last[0], Double(y) - last[1]) / Self.pointsPerSecond, 0.08), 0.4)]
        held = (h.startNs, [[to[0], to[1], 0]], h.pausedMs, true)
        touch([[last[0], last[1], 0], to], lift: false, done)
    }

    func touchPaused(_ ms: Int64) {
        held?.pausedMs += ms
    }

    func touchUp(done: @escaping (Outcome) -> Void) {
        guard let h = held, let first = h.points.first, let last = h.points.last else { return done(.refused) }
        held = nil
        if h.live { return touch([last], lift: true, done) }
        // A drag from a screen edge is a system gesture, which a replayed press doesn't always set off.
        if let action = SystemAction.from(dragFrom: CGPoint(x: first[0], y: first[1]), to: CGPoint(x: last[0], y: last[1]),
                                          paused: h.pausedMs >= Self.pauseMs, width: Double(width), height: Double(height)) {
            return perform(action, done)
        }
        let end = max(seconds(since: h.startNs), last[2] + 0.05)
        run(done) { try await $0.path(h.points + [[last[0], last[1], end]]) }
    }

    func touchCancel() {
        if let h = held, h.live, let last = h.points.last { touch([last], lift: true) { _ in } }
        held = nil
    }

    /// A swipe that stops before lifting, so content moves by the distance instead of flinging.
    func swipe(_ x1: Float, _ y1: Float, _ x2: Float, _ y2: Float, done: @escaping (Outcome) -> Void) {
        let w = Double(width)
        let h = Double(height)
        // Keep clear of the edges, where swipes become system gestures.
        let top = h * 0.06, bottom = h * 0.92, left = w * 0.04, right = w * 0.96
        var sx = Double(x1), sy = Double(y1), ex = Double(x2), ey = Double(y2)
        func shift(_ lo: Double, _ hi: Double, _ a: Double, _ b: Double) -> Double {
            if min(a, b) < lo { return lo - min(a, b) }
            if max(a, b) > hi { return hi - max(a, b) }
            return 0
        }
        let dy = shift(top, bottom, sy, ey), dx = shift(left, right, sx, ex)
        sy += dy; ey += dy; sx += dx; ex += dx
        // The first few points of movement start the scroll without moving content.
        let length = hypot(ex - sx, ey - sy)
        if length > 0 {
            let extra = Self.slop / length
            sx = min(max(sx - (ex - sx) * extra, left), right)
            sy = min(max(sy - (ey - sy) * extra, top), bottom)
        }
        let move = min(max(hypot(ex - sx, ey - sy) / 0.8, 180), 600) / 1000
        let path: [[Double]] = [[sx, sy, 0], [(sx + ex) / 2, (sy + ey) / 2, move / 2], [ex, ey, move], [ex, ey, move + 0.16]]
        run(done) { try await $0.path(path) }
    }

    func type(_ text: String, done: @escaping (Outcome) -> Void) {
        let pasted = client.pastes(text)
        let task = run({ done($0 == .done && pasted ? .pasted : $0) }) { try await $0.type(text) }
        if pasted { pasting = task }
    }

    func key(_ chord: KeyChord, done: @escaping (Outcome) -> Void) {
        if let action = SystemAction.from(chord) { return perform(action, done) }
        if let text = chord.typed { return type(text, done: done) }
        if chord.plain, !chord.shift, let typed = Self.plainKeys[chord.key] { return type(typed, done: done) }
        var mods: [String] = []
        if chord.cmd || chord.ctrl { mods.append("cmd") }
        if chord.alt { mods.append("alt") }
        if chord.shift { mods.append("shift") }
        run(done) { try await $0.key(chord.key, modifiers: mods) }
    }

    private func perform(_ action: SystemAction, _ done: @escaping (Outcome) -> Void) {
        let w = Double(width), h = Double(height)
        let at = turn
        run(done) { [self] client in
            if action == .spotlight {
                // Search opens with a swipe down on the home screen.
                try await client.home()
                try await Task.sleep(nanoseconds: 700_000_000)
                // Going home already changed the screen.
                if turn != at { throw RunnerClient.Failure.partial("Interrupted on the way to Search") }
                return try await client.path([[w / 2, h * 0.4, 0], [w / 2, h * 0.55, 0.15], [w / 2, h * 0.65, 0.3]])
            }
            if try await client.system(action) { return }
            guard let swipe = action.swipe(width: w, height: h) else { throw RunnerClient.Failure.rejected("Not available here") }
            try await client.path(swipe)
        }
    }

    /// Keys a keystroke with nothing held types as text, which works with the on-screen keyboard too.
    private static let plainKeys = ["enter": "\n", "backspace": "\u{8}", "tab": "\t", "space": " "]
    private static let slop = 8.0
    /// How fast a finger that is down moves to where it is sent next.
    private static let pointsPerSecond = 1200.0
    /// A wait this long with the finger down is a pause on purpose. Waits for the next picture don't count.
    private static let pauseMs: Int64 = 400

    private func seconds(since startNs: Int64) -> Double { Double(uptimeNs() - startNs) / 1e9 }

    /// One change to a live press, after the one before it: a lift must never overtake its press.
    private func touch(_ points: [[Double]], lift: Bool, _ done: @escaping (Outcome) -> Void) {
        let before = lastTouch
        let (client, at) = (client, turn)
        lastTouch = Task { @MainActor in
            await before?.value
            // Interrupted before it got to start: it must not reach the screen, which leaves nothing to lift.
            if lift ? !down : turn != at { return done(.refused) }
            down = !lift
            do {
                try await client.touch(points, lift: lift)
                done(.done)
            } catch RunnerClient.Failure.rejected {
                done(.invalid)
            } catch RunnerClient.Failure.partial {
                done(.partial)
            } catch {
                done(.refused)
                if !(error is CancellationError) { onLost() }
            }
        }
    }

    @discardableResult
    private func run(
        _ done: @escaping (Outcome) -> Void, _ work: @escaping @MainActor (ScreenControl) async throws -> Void
    ) -> Task<Void, Never> {
        let (client, at) = (client, turn)
        return Task { @MainActor in
            do {
                // Interrupted before it got to start: it must not reach the screen.
                if turn != at { throw CancellationError() }
                try await work(client)
                done(.done)
            } catch RunnerClient.Failure.rejected {
                done(.invalid)
            } catch RunnerClient.Failure.partial {
                done(.partial)
            } catch {
                done(.refused)
                if !(error is CancellationError) { onLost() }
            }
        }
    }
}
