@testable import Skydive
import XCTest

final class SpokenRepliesTests: XCTestCase {
    private let s: Int64 = 1_000_000_000

    func testSaysEachReplyOnceInOrder() {
        let r = SpokenReplies()
        XCTAssertTrue(r.offer("  Opening\n Settings ", nowNs: 0))
        XCTAssertFalse(r.offer("opening settings", nowNs: 1 * s))
        XCTAssertTrue(r.offer("Done", nowNs: 2 * s))
        XCTAssertEqual(r.next()?.text, "Opening Settings")
        XCTAssertEqual(r.next()?.text, "Done")
        XCTAssertNil(r.next())
    }

    func testSaysTheSameWordsAgainAfterAWhile() {
        let r = SpokenReplies(repeatNs: 10 * s)
        XCTAssertTrue(r.offer("Done", nowNs: 0))
        XCTAssertFalse(r.offer("Done", nowNs: 9 * s))
        XCTAssertTrue(r.offer("Done", nowNs: 11 * s))
    }

    func testDropsTheOldestWhenRepliesPileUp() {
        let r = SpokenReplies(backlog: 2)
        for t in ["one", "two", "three"] { r.offer(t, nowNs: 0) }
        XCTAssertEqual(Array(sequence(first: r.next(), next: { _ in r.next() }).compactMap { $0?.text }), ["two", "three"])
    }

    func testSkipsTextWithNothingToSayAndCapsLength() {
        let r = SpokenReplies()
        XCTAssertFalse(r.offer("  …  ", nowNs: 0))
        XCTAssertFalse(r.offer("", nowNs: 0))
        XCTAssertTrue(r.offer(String(repeating: "a", count: 1000), nowNs: 0))
        XCTAssertEqual(r.next()?.text.count, SpokenReplies.maxChars)
    }

    func testClearForgetsWhatWasWaiting() {
        let r = SpokenReplies()
        r.offer("one", nowNs: 0)
        r.clear()
        XCTAssertNil(r.next())
    }

    func testClearMakesATakenReplyStale() {
        let r = SpokenReplies()
        r.offer("old answer", nowNs: 0)
        let taken = r.next()!
        XCTAssertEqual(taken.generation, r.generation)
        // A hush after the reply left the queue but before it was spoken.
        r.clear()
        XCTAssertNotEqual(taken.generation, r.generation)
        r.offer("new answer", nowNs: 0)
        XCTAssertEqual(r.next()?.generation, r.generation)
    }
}
