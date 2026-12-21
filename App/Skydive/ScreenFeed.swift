import Foundation

/// Stamps video frames with when the screen looked like them.
struct FeedClock {
    /// A frame reaches the app well within this of the screen changing.
    let lagNs: Int64
    private(set) var stampNs = Int64.min
    private(set) var arrivedNs = Int64.min

    init(lagNs: Int64) {
        self.lagNs = lagNs
    }

    /// The stamp for a frame captured at `captureNs` that arrived at `nowNs`. Frames show the screen in
    /// the order they arrive, so a stamp never goes back.
    mutating func arrived(captureNs: Int64, nowNs: Int64) -> Int64 {
        stampNs = max(min(captureNs, nowNs), stampNs + 1)
        arrivedNs = nowNs
        return stampNs
    }

    /// The latest time the last frame is known to show the screen at: a change since would have arrived
    /// by now. Nil when that says nothing new.
    mutating func still(nowNs: Int64) -> Int64? {
        let at = nowNs - lagNs
        guard arrivedNs != .min, at >= arrivedNs, at > stampNs else { return nil }
        stampNs = at
        return at
    }
}

/// Where the app leaves the extension its ticket: the shared keychain group, or elsewhere in tests.
struct TicketDesk: Sendable {
    var publish: @Sendable (ScreenFrames.Ticket) -> Bool
    var withdraw: @Sendable () -> Void

    static let keychain = TicketDesk(publish: { ScreenFrames.publish($0) }, withdraw: { ScreenFrames.withdraw() })
}

/// The screen as video from the broadcast extension, while the user shares the screen with the app.
/// It listens only between `start` and `stop`, so the sharing can't outlive a session.
final class ScreenFeed: @unchecked Sendable {
    static let lagNs: Int64 = 100_000_000

    private let desk: TicketDesk
    private let lock = NSLock()
    /// Changes at every start and stop: the thread of an earlier run winds up.
    private var run = 0
    private var connectedValue = false
    private var last: RunnerClient.Frame?
    private var clock = FeedClock(lagNs: lagNs)
    private var sink: AsyncStream<RunnerClient.Frame>.Continuation?

    init(desk: TicketDesk = .keychain) {
        self.desk = desk
    }

    /// The screen is being shared.
    var connected: Bool { lock.withLock { connectedValue } }

    /// Listens for the extension and tells `changed` when sharing starts and stops. False when the
    /// extension can't be told where.
    func start(_ changed: @escaping @Sendable (Bool) -> Void) -> Bool {
        guard let (listener, port) = ScreenFrames.listen() else { return false }
        guard let ticket = ScreenFrames.Ticket(port: port), desk.publish(ticket) else {
            close(listener)
            return false
        }
        let mine = lock.withLock { () -> Int in
            reset()
            return run
        }
        Thread.detachNewThread { [self] in serve(listener, ticket.key, mine, changed) }
        return true
    }

    func stop() {
        lock.withLock { reset() }
        desk.withdraw()
    }

    private func reset() {
        run += 1
        connectedValue = false
        last = nil
        clock = FeedClock(lagNs: Self.lagNs)
        sink?.finish()
        sink = nil
    }

    /// The frames as they arrive. Only the newest waits for a slow reader.
    func frames() -> AsyncStream<RunnerClient.Frame> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            lock.withLock {
                sink?.finish()
                sink = continuation
            }
        }
    }

    /// The last frame again, as the screen a moment ago: video sends nothing while the screen is still.
    /// Nil while frames are arriving, and when it would say nothing new.
    func still(nowNs: Int64) -> RunnerClient.Frame? {
        lock.withLock {
            guard let last, let at = clock.still(nowNs: nowNs) else { return nil }
            return RunnerClient.Frame(pixels: last.pixels, width: last.width, height: last.height, stride: last.stride, captureNs: at)
        }
    }

    private func serve(_ listener: Int32, _ key: [UInt8], _ mine: Int, _ changed: (Bool) -> Void) {
        let going = { [self] in lock.withLock { run == mine } }
        defer { close(listener) }
        while going() {
            let fd = ScreenFrames.accept(listener, within: 250)
            guard fd >= 0 else { continue }
            guard ScreenFrames.greetExtension(fd, key, while: going) else {
                close(fd)
                continue
            }
            let mark = { [self] (on: Bool) -> Bool in
                lock.withLock {
                    guard run == mine else { return false }
                    connectedValue = on
                    if !on { last = nil }
                    return true
                }
            }
            if mark(true) {
                changed(true)
                receive(fd, mine, going)
            }
            close(fd)
            if mark(false) { changed(false) }
        }
    }

    private func receive(_ fd: Int32, _ mine: Int, _ going: () -> Bool) {
        var head = [UInt8](repeating: 0, count: ScreenFrames.headerSize)
        while going() {
            guard head.withUnsafeMutableBytes({ ScreenFrames.readAll(fd, $0.baseAddress!, $0.count, while: going) }),
                  let header = ScreenFrames.Header(head) else { return }
            var pixels = Data(count: header.length)
            guard pixels.withUnsafeMutableBytes({ ScreenFrames.readAll(fd, $0.baseAddress!, $0.count, while: going) }) else { return }
            let now = uptimeNs()
            lock.withLock {
                guard run == mine else { return }
                let stamp = clock.arrived(captureNs: header.captureNs, nowNs: now)
                let frame = RunnerClient.Frame(pixels: pixels, width: header.width, height: header.height, stride: header.stride, captureNs: stamp)
                last = frame
                sink?.yield(frame)
            }
        }
    }
}
