import Foundation

/// Which replies are read aloud, in order. The same words are said once even when ChatGPT shows them
/// twice, and when replies pile up faster than they can be said, the oldest unsaid ones are dropped.
final class SpokenReplies {
    static let maxChars = 600

    /// A reply taken from the queue, with the generation it was taken in.
    struct Reply: Equatable {
        let text: String
        let generation: Int
    }

    /// Bumped by `clear()`: a reply taken in an older generation is no longer wanted.
    private(set) var generation = 0

    private let repeatNs: Int64
    private let backlog: Int
    private var said: [(key: String, at: Int64)] = []
    private var pending: [String] = []

    init(repeatNs: Int64 = 10_000_000_000, backlog: Int = 2) {
        self.repeatNs = repeatNs
        self.backlog = backlog
    }

    /// Queues `text` unless it has nothing to say or was just said.
    @discardableResult
    func offer(_ text: String, nowNs: Int64) -> Bool {
        let words = String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(Self.maxChars))
        guard words.contains(where: { $0.isLetter || $0.isNumber }) else { return false }
        let key = words.lowercased()
        said.removeAll { nowNs - $0.at > repeatNs }
        if said.contains(where: { $0.key == key }) { return false }
        said.append((key, nowNs))
        pending.append(words)
        if pending.count > backlog { pending.removeFirst(pending.count - backlog) }
        return true
    }

    func next() -> Reply? {
        pending.isEmpty ? nil : Reply(text: pending.removeFirst(), generation: generation)
    }

    /// Drops the replies waiting, and makes those already taken stale.
    func clear() {
        pending.removeAll()
        generation += 1
    }
}
