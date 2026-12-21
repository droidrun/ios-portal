import XCTest

/// Not a test: keeps the runner alive, serving the app's screen and input requests on 127.0.0.1.
final class AutopilotRunner: XCTestCase {
    func testServe() throws {
        continueAfterFailure = true
        let env = ProcessInfo.processInfo.environment
        let port = UInt16(env["SKYDIVE_RUNNER_PORT"] ?? "") ?? 6643
        XCTAssertTrue(EventSynth.available(), "This Xcode's XCTest can't synthesize touches")
        let hands = Hands(token: Hands.storedToken())
        let server = try LoopbackHTTPServer(port: port) { request, reply in hands.handle(request, reply) }
        let listening = expectation(description: "listening")
        var failure: Error?
        server.start { error in
            failure = error
            listening.fulfill()
        }
        wait(for: [listening], timeout: 10)
        if let failure { throw failure }

        let app = XCUIApplication()
        app.launchEnvironment["SKYDIVE_RUNNER_TOKEN"] = hands.token
        app.launchEnvironment["SKYDIVE_RUNNER_PORT"] = String(port)
        app.launch()
        print("Control runner ready on 127.0.0.1:\(port)")

        // Serve until the run is stopped from the Mac.
        wait(for: [expectation(description: "serving")], timeout: 365 * 24 * 3600)
        server.stop()
    }
}
