#if !targetEnvironment(simulator)
import Foundation
import os

/// Starts the control runner from the phone itself, with no Mac: the pairing file and the on-phone VPN reach
/// the phone's own test service, which launches the installed runner the way Xcode does. iOS ends a runner
/// about half a minute after whoever started it goes away, so the app holds on to it while a session runs.
enum OwnRunner {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    private static let logger = Logger(subsystem: "com.mobilerun.portal", category: "runner")
    private static let work = DispatchQueue(label: "com.mobilerun.portal.runner")
    /// The hold on the runner this app started. Only read and set on `work`.
    private static var held: OpaquePointer?
    /// The last stop. The next start waits for it: a runner that was told to stop answers for a moment more.
    private static let ending = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

    /// Whether this phone was paired, which is what starting the runner here takes.
    static var ready: Bool { FileManager.default.fileExists(atPath: DirectControl.pairingFile.path) }

    private static var bundleId: String { (Bundle.main.bundleIdentifier ?? "com.mobilerun.portal") + ".runner.xctrunner" }

    /// The runner, started first if none is serving.
    static func client() async throws -> RunnerClient {
        let client = RunnerClient.own()
        await ending.withLock { $0 }?.value
        // A runner this app started and no longer holds, after the app was killed, is about to be ended by
        // iOS: a new one takes its place.
        if let info = try? await client.info(), await holding() || !info.own { return client }
        let began = uptimeNs()
        do {
            try await Loopback.start()
            try await launch(client)
            for _ in 0..<40 {
                if (try? await client.info()) != nil {
                    logger.notice("Runner started in \((uptimeNs() - began) / 1_000_000, privacy: .public) ms")
                    return client
                }
                try await Task.sleep(nanoseconds: 250_000_000)
            }
            throw Failure(errorDescription: "The control runner started but doesn't answer")
        } catch {
            await release()
            throw error
        }
    }

    /// Ends the runner this app started and lets go of it. A runner started from a Mac isn't touched.
    static func stop(_ client: RunnerClient) {
        ending.withLock { last in
            last = Task { [last] in
                await last?.value
                if let info = try? await client.info(), info.own {
                    try? await client.stop()
                    for _ in 0..<20 {
                        guard (try? await client.info()) != nil else { break }
                        try? await Task.sleep(nanoseconds: 50_000_000)
                    }
                }
                await release()
            }
        }
    }

    private static func launch(_ client: RunnerClient) async throws {
        let (bundleId, env, pairing) = (bundleId, client.environment, DirectControl.pairingFile.path)
        let major = UInt8(clamping: ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            work.async {
                if let held { sd_runner_stop(held) }
                var err = [CChar](repeating: 0, count: 1024)
                held = sd_runner_start(Loopback.address, pairing, bundleId, env, major, &err, err.count)
                if held != nil {
                    c.resume()
                } else {
                    logger.error("Runner start failed: \(String(cString: err), privacy: .public)")
                    c.resume(throwing: Failure(errorDescription: "Couldn't start the control runner on this iPhone"))
                }
            }
        }
    }

    private static func holding() async -> Bool {
        await withCheckedContinuation { c in work.async { c.resume(returning: held != nil) } }
    }

    private static func release() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            work.async {
                if let runner = held {
                    held = nil
                    sd_runner_stop(runner)
                }
                // Also after a start that failed: it leaves no runner to hold, but had brought the VPN up.
                Loopback.stop()
                c.resume()
            }
        }
    }
}
#endif
