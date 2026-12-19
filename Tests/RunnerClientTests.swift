import XCTest
@testable import Skydive

final class RunnerClientTests: XCTestCase {
    func testTheAppMakesItsRunnerTokenOnceAndKeepsIt() throws {
        let name = "runner-client-tests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertNil(RunnerClient.configured(defaults))

        let first = RunnerClient.own(defaults).environment
        XCTAssertNotNil(first.range(of: #"^SKYDIVE_RUNNER_TOKEN=[0-9a-f]{64}\nSKYDIVE_RUNNER_PORT=6643$"#, options: .regularExpression))
        XCTAssertEqual(RunnerClient.own(defaults).environment, first)
    }
}
