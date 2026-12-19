import XCTest

/// Not a test: keeps the runner alive, serving the app's screen and input requests on 127.0.0.1.
final class SkydiveRunner: XCTestCase {
    func testServe() throws {
        continueAfterFailure = true
        let env = ProcessInfo.processInfo.environment
        let port = UInt16(env["SKYDIVE_RUNNER_PORT"] ?? "") ?? 6643
        XCTAssertTrue(EventSynth.available(), "This Xcode's XCTest can't synthesize touches")
        // Started by the app itself, the runner takes the token the app chose and leaves the app as it is.
        let own = env["SKYDIVE_RUNNER_TOKEN"].flatMap { $0.count == 64 ? $0 : nil }
        let serving = expectation(description: "serving")
        serving.assertForOverFulfill = false
        let hands = Hands(token: own ?? Hands.storedToken(), own: own != nil) { serving.fulfill() }
        let server = try LoopbackHTTPServer(port: port) { request, reply in hands.handle(request, reply) }
        let listening = expectation(description: "listening")
        var failure: Error?
        server.start { error in
            failure = error
            listening.fulfill()
        }
        wait(for: [listening], timeout: 10)
        if let failure { throw failure }

        if own == nil {
            let app = XCUIApplication()
            app.launchEnvironment["SKYDIVE_RUNNER_TOKEN"] = hands.token
            app.launchEnvironment["SKYDIVE_RUNNER_PORT"] = String(port)
            app.launch()
        }
        print("Skydive runner ready on 127.0.0.1:\(port)")

        // Serve until the run is stopped from the Mac, or the app that started it says so.
        wait(for: [serving], timeout: 365 * 24 * 3600)
        server.stop()
        // Nobody waits for the result of a run the app started: leaving takes "Automation Running" away at once.
        if own != nil { exit(0) }
    }
}
