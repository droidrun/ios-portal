#if DEBUG && !targetEnvironment(simulator)
import UIKit

/// Development check of the runner the app starts itself, run by launching with SKYDIVE_RUNNER_CHECK=1: starts
/// it, looks at the screen through it after 40 seconds, goes home, swipes, and stops it, noting each step in
/// Documents/runner-check.txt.
enum RunnerSelfCheck {
    @MainActor
    static func runIfAsked() {
        guard ProcessInfo.processInfo.environment["SKYDIVE_RUNNER_CHECK"] == "1" else { return }
        Task { await run() }
    }

    @MainActor
    private static func run() async {
        var lines: [String] = []
        func note(_ line: String) {
            lines.append(line)
            try? lines.joined(separator: "\n").write(to: URL.documentsDirectory.appending(path: "runner-check.txt"), atomically: true, encoding: .utf8)
        }
        guard OwnRunner.ready else { return note("not set up: no pairing file") }
        let task = UIApplication.shared.beginBackgroundTask()
        defer { UIApplication.shared.endBackgroundTask(task) }
        func step(_ name: String, _ work: () async throws -> String) async -> Bool {
            let started = uptimeNs()
            do {
                let said = try await work()
                note("\(name): ok in \((uptimeNs() - started) / 1_000_000) ms\(said.isEmpty ? "" : " (\(said))")")
                return true
            } catch {
                note("\(name): FAILED \(error.localizedDescription)")
                return false
            }
        }
        func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

        var found: RunnerClient?
        guard await step("start", { found = try await OwnRunner.client(); return "" }), let client = found else { return }
        var size = CGSize.zero
        _ = await step("info") {
            let info = try await client.info()
            size = CGSize(width: info.width, height: info.height)
            return "\(Int(info.width))x\(Int(info.height)), started by the app: \(info.own)"
        }
        var inApp: RunnerClient.Frame?
        _ = await step("picture") {
            let frame = try await client.frame()
            inApp = frame
            return "\(frame.width)x\(frame.height)"
        }
        // iOS ends a runner nobody holds after about half a minute: this one has to outlast that.
        await pause(40)
        _ = await step("picture after 40 s") { let frame = try await client.frame(); return "\(frame.width)x\(frame.height)" }
        _ = await step("home") { try await client.home(); return "" }
        await pause(1.5)
        var atHome: RunnerClient.Frame?
        _ = await step("picture at home") {
            let frame = try await client.frame()
            atHome = frame
            return "screen changed: \(frame.pixels != inApp?.pixels)"
        }
        _ = await step("swipe") {
            let y = size.height * 0.5
            try await client.path([[size.width * 0.8, y, 0], [size.width * 0.5, y, 0.1], [size.width * 0.2, y, 0.2]])
            return ""
        }
        await pause(1)
        _ = await step("picture after the swipe") {
            let frame = try await client.frame()
            return "screen changed: \(frame.pixels != atHome?.pixels)"
        }
        _ = await step("swipe back") {
            let y = size.height * 0.5
            try await client.path([[size.width * 0.2, y, 0], [size.width * 0.5, y, 0.1], [size.width * 0.8, y, 0.2]])
            return ""
        }
        client.close()
        await pause(1.5)
        let gone = (try? await client.info()) == nil
        note("runner gone after stop: \(gone)")
        note("done")
    }
}
#endif
