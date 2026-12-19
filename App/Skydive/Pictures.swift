import Foundation

/// The pictures sent to the server, so a command can be checked against the picture it was chosen from.
/// A picture is fresh when it was captured after the last input settled: anything older shows a screen
/// that may no longer exist. Taps are the exception: ChatGPT plans several on one picture, as on a keypad,
/// and they run one after another. Thread-safe: the encoder registers, the session reads.
final class Pictures {
    final class Picture {
        let stamp: Int64
        let width: Int
        let height: Int
        let captureNs: Int64
        let generation: Int

        init(stamp: Int64, width: Int, height: Int, captureNs: Int64, generation: Int) {
            self.stamp = stamp
            self.width = width
            self.height = height
            self.captureNs = captureNs
            self.generation = generation
        }
    }

    private let keepNs: Int64
    private let cap: Int
    private let settleNs: Int64
    private let lock = NSLock()
    private var list: [Picture] = []
    private var freshAfterNs = Int64.min
    private var burstFromNs = Int64.max
    private var lastStamp = Int64.min
    private var generationValue = 0
    private var lastCaptureNsValue = Int64.min

    init(keepNs: Int64 = 30_000_000_000, cap: Int = 1024, settleNs: Int64 = 60_000_000) {
        self.keepNs = keepNs
        self.cap = cap
        self.settleNs = settleNs
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    var generation: Int { locked { generationValue } }
    var lastCaptureNs: Int64 { locked { lastCaptureNsValue } }
    var freshAfter: Int64 { locked { freshAfterNs } }

    func add(_ stamp: Int64, _ width: Int, _ height: Int, _ captureNs: Int64) {
        locked {
            guard stamp > lastStamp else { return }
            lastStamp = stamp
            lastCaptureNsValue = max(lastCaptureNsValue, captureNs)
            list.append(Picture(stamp: stamp, width: width, height: height, captureNs: captureNs, generation: generationValue))
            // Long enough for a slow reply to still find the picture it was planned on.
            var drop = 0
            while drop < list.count && (list.count - drop > cap || list[drop].captureNs < lastCaptureNsValue - keepNs) { drop += 1 }
            if drop > 0 { list.removeFirst(drop) }
        }
    }

    func find(_ stamp: Int64) -> Picture? {
        locked { list.last(where: { $0.stamp == stamp }).flatMap { $0.generation == generationValue ? $0 : nil } }
    }

    func newest() -> Picture? {
        locked { list.last.flatMap { $0.generation == generationValue ? $0 : nil } }
    }

    /// Whether a picture taken at `captureNs` shows the screen as the last input left it.
    func isCurrent(_ captureNs: Int64) -> Bool { locked { captureNs >= freshAfterNs } }

    func isFresh(_ p: Picture) -> Bool {
        locked { p.generation == generationValue && p.captureNs >= freshAfterNs }
    }

    /// Whether a tap planned on `p` follows the last tap: `p` is the picture that tap was planned on, or a
    /// later one.
    func inBurst(_ p: Picture) -> Bool {
        locked { p.generation == generationValue && p.captureNs >= burstFromNs }
    }

    /// A real input finished at `atNs`: every picture captured before it settled is out of date. After a
    /// tap, `tapOn`, the picture it was planned on, stays good for the taps that follow it.
    func inputDone(_ atNs: Int64, tapOn: Picture? = nil) {
        locked {
            freshAfterNs = max(freshAfterNs, atNs + settleNs)
            burstFromNs = tapOn?.captureNs ?? Int64.max
        }
    }

    /// A command didn't run, so the taps planned after it no longer follow one another.
    func endBurst() {
        locked { burstFromNs = Int64.max }
    }

    /// True once a picture captured after the last input has arrived.
    func hasFresh() -> Bool { locked { lastCaptureNsValue >= freshAfterNs } }

    /// The screen changed in a way pictures cannot show (rotation): forget them all.
    func newGeneration() {
        locked {
            generationValue += 1
            burstFromNs = Int64.max
            list.removeAll()
        }
    }
}
