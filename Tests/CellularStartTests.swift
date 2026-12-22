@testable import Autopilot
import XCTest

@MainActor
final class CellularStartTests: XCTestCase {
    private struct Refused: Error {}

    private var defaults: UserDefaults!
    private var opened: [String] = []
    private var log: [String] = []

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: "CellularStartTests")
        defaults.removePersistentDomain(forName: "CellularStartTests")
        opened = []
        log = []
    }

    private func start(limit: Duration = .seconds(20), grace: Duration = .milliseconds(20), opens: Bool = true) -> CellularStart {
        CellularStart(limit: limit, grace: grace, defaults: defaults) { [weak self] url in
            self?.opened.append(url.absoluteString)
            return opens
        }
    }

    /// Lets what is ready to run on the main actor run.
    private func settle() async { try? await Task.sleep(for: .milliseconds(50)) }

    func testConnectsOnceDataIsOffAndHoldsTheShortcutUntilThen() async throws {
        let start = start()
        let app = Task {
            try await start.run {
                self.log.append("connecting")
                try await Task.sleep(for: .milliseconds(100))
                self.log.append("connected")
            }
        }
        await settle()
        XCTAssertEqual(opened, ["shortcuts://run-shortcut?name=Autopilot"])
        XCTAssertEqual(log, [])
        XCTAssertFalse(start.known)
        await start.dataIsOff()
        log.append("data on")
        XCTAssertEqual(log, ["connecting", "connected", "data on"])
        XCTAssertTrue(start.known)
        try await app.value
    }

    func testTheShortcutGoesOnWhenConnectingFails() async {
        let start = start()
        let app = Task { try await start.run { throw Refused() } }
        await settle()
        await start.dataIsOff()
        let result = await app.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is Refused) }
    }

    func testTheShortcutGoesOnWhenConnectingTakesTooLong() async throws {
        let start = start(limit: .milliseconds(50))
        let app = Task {
            try await start.run {
                try await Task.sleep(for: .milliseconds(300))
                self.log.append("connected")
            }
        }
        await settle()
        await start.dataIsOff()
        XCTAssertEqual(log, [])
        try await app.value
        XCTAssertEqual(log, ["connected"])
    }

    func testTheShortcutRunByItselfChangesNothing() async {
        let start = start()
        await start.dataIsOff()
        XCTAssertTrue(start.known)
        XCTAssertEqual(opened, [])
    }

    func testSaysWhenShortcutsDoesNotOpen() async {
        let start = start(opens: false)
        do {
            try await start.run { XCTFail("connected") }
            XCTFail("ran")
        } catch {
            XCTAssertTrue(error is CellularStart.NotRun)
        }
    }

    func testSaysWhenTheUserComesBackWithoutIt() async {
        defaults.set(true, forKey: "cellularShortcut")
        let start = start()
        let app = Task { try await start.run { XCTFail("connected") } }
        await settle()
        // Coming back counts only after leaving, as for a prompt over the app.
        start.cameBack()
        await settle()
        XCTAssertTrue(start.known)
        start.wentAway()
        start.cameBack()
        let result = await app.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CellularStart.NotRun) }
        XCTAssertFalse(start.known)
    }

    func testStoppingEndsTheWait() async {
        defaults.set(true, forKey: "cellularShortcut")
        let start = start()
        let app = Task { try await start.run { XCTFail("connected") } }
        await settle()
        app.cancel()
        let result = await app.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertTrue(start.known)
        // The shortcut comes too late, and turns the data back on at once.
        await start.dataIsOff()
    }
}
