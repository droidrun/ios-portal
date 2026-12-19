#if DEBUG && !targetEnvironment(simulator)
import UIKit

/// Development check of direct control, run by launching with SKYDIVE_DIRECT_CHECK=1: goes home, opens search,
/// types and clears it, and saves what the screen showed at each step to Documents/direct-check*.
enum DirectSelfCheck {
    @MainActor
    static func runIfAsked() {
        guard ProcessInfo.processInfo.environment["SKYDIVE_DIRECT_CHECK"] == "1" else { return }
        Task { await run() }
    }

    @MainActor
    private static func run() async {
        var lines: [String] = []
        func note(_ line: String) {
            lines.append(line)
            try? lines.joined(separator: "\n").write(to: URL.documentsDirectory.appending(path: "direct-check.txt"), atomically: true, encoding: .utf8)
        }
        guard DirectControl.ready else { return note("not set up: no pairing file, or iOS below 27") }
        let task = UIApplication.shared.beginBackgroundTask()
        defer { UIApplication.shared.endBackgroundTask(task) }
        let control = DirectControl()
        func step(_ name: String, _ work: () async throws -> Void) async -> Bool {
            let started = uptimeNs()
            do {
                try await work()
                note("\(name): ok in \((uptimeNs() - started) / 1_000_000) ms")
                return true
            } catch {
                note("\(name): FAILED \(error.localizedDescription)")
                return false
            }
        }
        func shot(_ n: Int) async {
            _ = await step("picture \(n)") {
                let f = try await control.frame()
                note("picture \(n): \(f.width)x\(f.height), \((uptimeNs() - f.captureNs) / 1_000_000) ms old, app \(UIApplication.shared.applicationState == .active ? "in front" : "in background")")
                guard let provider = CGDataProvider(data: f.pixels as CFData),
                      let image = CGImage(width: f.width, height: f.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: f.stride,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                                          provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
                      let png = UIImage(cgImage: image).pngData() else { return }
                try png.write(to: URL.documentsDirectory.appending(path: "direct-check-\(n).png"))
            }
        }
        var size = CGSize.zero
        guard await step("connect", { let i = try await control.info(); size = CGSize(width: i.width, height: i.height) }) else { return }
        await shot(1)
        _ = await step("home") { try await control.home() }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        await shot(2)
        let w = size.width, h = size.height
        _ = await step("swipe down") { try await control.path([[w / 2, h * 0.4, 0], [w / 2, h * 0.55, 0.15], [w / 2, h * 0.65, 0.3]]) }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        _ = await step("type") { try await control.type("Calc 1+2?") }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        await shot(3)
        _ = await step("clear") { try await control.type(String(repeating: "\u{8}", count: 9)) }
        try? await Task.sleep(nanoseconds: 700_000_000)
        await shot(4)
        _ = await step("home again") { try await control.home() }
        control.close()
        note("done")
    }
}
#endif
