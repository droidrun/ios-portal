@testable import Skydive
import XCTest

final class ScreenControlTests: XCTestCase {
    private final class Still: ScreenControl, @unchecked Sendable {
        let lostMessage = "lost"
        func info() async throws -> RunnerClient.Info { RunnerClient.Info(width: 1, height: 1) }
        func frame() async throws -> RunnerClient.Frame {
            RunnerClient.Frame(pixels: Data(count: 4), width: 1, height: 1, stride: 4, captureNs: 500)
        }
        func path(_ points: [[Double]]) async throws {}
        func type(_ text: String) async throws {}
        func key(_ name: String, modifiers: [String]) async throws {}
        func home() async throws {}
        func system(_ action: SystemAction) async throws -> Bool { false }
        func close() {}
    }

    func testAPictureThatIsNotWantedIsDropped() async throws {
        let control = Still()
        let kept = try await control.frame(wanted: { $0 >= 500 })
        XCTAssertEqual(kept?.captureNs, 500)
        let dropped = try await control.frame(wanted: { $0 > 500 })
        XCTAssertNil(dropped)
    }
}
