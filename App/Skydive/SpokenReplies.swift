import Foundation

/// Which replies are read aloud, in order. A reply is said once even when ChatGPT shows it twice, or
/// writes it again with a word or two changed, and when replies pile up faster than they can be said,
/// the oldest unsaid ones are dropped.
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
    private var said: [(words: [String], at: Int64)] = []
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
        let key = words.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        said.removeAll { nowNs - $0.at > repeatNs }
        if said.contains(where: { Self.same($0.words, key) }) { return false }
        said.append((key, nowNs))
        pending.append(words)
        if pending.count > backlog { pending.removeFirst(pending.count - backlog) }
        return true
    }

    /// Whether two replies say the same thing. Short ones have to match word for word.
    private static func same(_ a: [String], _ b: [String]) -> Bool {
        if a == b { return true }
        guard min(a.count, b.count) >= 6 else { return false }
        var left = Dictionary(a.map { ($0, 1) }, uniquingKeysWith: +)
        var shared = 0
        for word in b where left[word, default: 0] > 0 {
            left[word, default: 0] -= 1
            shared += 1
        }
        return Double(shared) >= 0.85 * Double(max(a.count, b.count))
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
