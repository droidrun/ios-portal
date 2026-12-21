@testable import Autopilot
import XCTest

final class ScreenFeedTests: XCTestCase {
    func testAHeaderSurvivesTheTrip() {
        let header = ScreenFrames.Header(width: 540, height: 1173, stride: 2176, captureNs: 123_456_789_012)
        let bytes = header.encoded()
        XCTAssertEqual(bytes.count, ScreenFrames.headerSize)
        XCTAssertEqual(ScreenFrames.Header(bytes), header)
        XCTAssertEqual(header.length, 2176 * 1173)
    }

    func testRefusesWhatIsNotAFrame() {
        var bytes = ScreenFrames.Header(width: 540, height: 1173, stride: 2160, captureNs: 1).encoded()
        XCTAssertNil(ScreenFrames.Header(Array(bytes.dropLast())))
        bytes[0] ^= 0xFF
        XCTAssertNil(ScreenFrames.Header(bytes))
        XCTAssertNil(ScreenFrames.Header(ScreenFrames.Header(width: 540, height: 100_000, stride: 2160, captureNs: 1).encoded()))
        XCTAssertNil(ScreenFrames.Header(ScreenFrames.Header(width: 540, height: 1173, stride: 100, captureNs: 1).encoded()))
    }

    func testScalesTheShortEdgeDown() {
        XCTAssertTrue(ScreenFrames.size(width: 1320, height: 2868) == (540, 1173))
        XCTAssertTrue(ScreenFrames.size(width: 2868, height: 1320) == (1173, 540))
        XCTAssertTrue(ScreenFrames.size(width: 320, height: 480) == (320, 480))
    }

    func testFrameStampsNeverGoBack() {
        var clock = FeedClock(lagNs: 100)
        XCTAssertEqual(clock.arrived(captureNs: 1_000, nowNs: 1_020), 1_000)
        XCTAssertEqual(clock.arrived(captureNs: 990, nowNs: 1_030), 1_001)
        // A frame can't show the screen later than it arrived.
        XCTAssertEqual(clock.arrived(captureNs: 9_000, nowNs: 1_040), 1_040)
    }

    func testAStillScreenIsTheLastFrameOnceAChangeWouldHaveArrived() {
        var clock = FeedClock(lagNs: 100)
        XCTAssertNil(clock.still(nowNs: 5_000))
        _ = clock.arrived(captureNs: 1_000, nowNs: 1_020)
        XCTAssertNil(clock.still(nowNs: 1_119))
        XCTAssertEqual(clock.still(nowNs: 1_120), 1_020)
        XCTAssertNil(clock.still(nowNs: 1_120))
        XCTAssertEqual(clock.still(nowNs: 1_500), 1_400)
        // A frame after that still counts as later.
        XCTAssertEqual(clock.arrived(captureNs: 1_390, nowNs: 1_510), 1_401)
        XCTAssertNil(clock.still(nowNs: 1_600))
    }

    func testATicketSurvivesTheKeychain() {
        let ticket = ScreenFrames.Ticket(port: 51_234, key: Array(0..<32))
        XCTAssertEqual(ScreenFrames.Ticket(ticket.encoded), ticket)
        XCTAssertNil(ScreenFrames.Ticket(ticket.encoded.dropLast()))
        XCTAssertNotEqual(ScreenFrames.Ticket(port: 1)?.key, ScreenFrames.Ticket(port: 1)?.key)
    }

    /// Holds the ticket a feed leaves, in place of the keychain.
    private final class Desk: @unchecked Sendable {
        var ticket: ScreenFrames.Ticket?

        func feed() -> ScreenFeed {
            ScreenFeed(desk: TicketDesk(publish: { self.ticket = $0; return true }, withdraw: { self.ticket = nil }))
        }
    }

    func testFramesFromABroadcastComeOutInOrder() async throws {
        let desk = Desk()
        let feed = desk.feed()
        let started = expectation(description: "broadcast started")
        let stopped = expectation(description: "broadcast stopped")
        guard feed.start({ on in (on ? started : stopped).fulfill() }) else { throw XCTSkip("No socket here") }
        let frames = feed.frames()
        let fd = ScreenFrames.connect(try XCTUnwrap(desk.ticket))
        XCTAssertGreaterThanOrEqual(fd, 0)
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(feed.connected)

        let now = uptimeNs()
        let header = ScreenFrames.Header(width: 4, height: 2, stride: 16, captureNs: now - 1_000_000)
        let pixels = [UInt8](0..<32)
        XCTAssertTrue(header.encoded().withUnsafeBytes { ScreenFrames.writeAll(fd, $0.baseAddress!, $0.count) })
        XCTAssertTrue(pixels.withUnsafeBytes { ScreenFrames.writeAll(fd, $0.baseAddress!, $0.count) })
        var iterator = frames.makeAsyncIterator()
        let frame = await iterator.next()
        XCTAssertEqual(frame?.captureNs, now - 1_000_000)
        XCTAssertEqual(frame.map { [UInt8]($0.pixels) }, pixels)
        XCTAssertEqual(frame?.stride, 16)

        XCTAssertNil(feed.still(nowNs: uptimeNs()))
        let later = uptimeNs() + ScreenFeed.lagNs
        XCTAssertEqual(feed.still(nowNs: later)?.captureNs, later - ScreenFeed.lagNs)

        close(fd)
        await fulfillment(of: [stopped], timeout: 2)
        XCTAssertFalse(feed.connected)
        XCTAssertNil(feed.still(nowNs: uptimeNs() + 10 * ScreenFeed.lagNs))
        feed.stop()
        XCTAssertNil(desk.ticket)
    }

    func testOnlyTheExtensionGetsIn() async throws {
        let desk = Desk()
        let feed = desk.feed()
        let started = expectation(description: "broadcast started")
        guard feed.start({ on in if on { started.fulfill() } }) else { throw XCTSkip("No socket here") }
        defer { feed.stop() }
        let ticket = try XCTUnwrap(desk.ticket)
        XCTAssertEqual(ScreenFrames.connect(ScreenFrames.Ticket(port: ticket.port, key: [UInt8](repeating: 7, count: 32))), -1)
        XCTAssertFalse(feed.connected)

        // A stranger that only says nothing waits out the greeting and doesn't keep the extension out.
        let stranger = try XCTUnwrap(Self.connectWithoutGreeting(ticket.port))
        defer { close(stranger) }
        let fd = ScreenFrames.connect(ticket)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        await fulfillment(of: [started], timeout: 5)
        XCTAssertTrue(feed.connected)
    }

    func testTheScreenGoesOnlyToTheApp() throws {
        guard let (listener, port) = ScreenFrames.listen() else { throw XCTSkip("No socket here") }
        defer { close(listener) }
        // Something else on the app's old port answers without the key.
        Thread.detachNewThread {
            let fd = ScreenFrames.accept(listener, within: 2_000)
            guard fd >= 0 else { return }
            let reply = [UInt8](repeating: 1, count: 64)
            _ = reply.withUnsafeBytes { ScreenFrames.writeAll(fd, $0.baseAddress!, $0.count) }
            _ = ScreenFrames.readable(fd, within: 3_000)
            close(fd)
        }
        XCTAssertEqual(ScreenFrames.connect(try XCTUnwrap(ScreenFrames.Ticket(port: port))), -1)
    }

    private static func connectWithoutGreeting(_ port: UInt16) -> Int32? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = in_addr_t(0x7F00_0001).bigEndian
        let done = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        return fd >= 0 && done == 0 ? fd : nil
    }
}
