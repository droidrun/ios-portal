#if DEBUG && !targetEnvironment(simulator)
import AVFAudio
import UIKit

/// Development check of direct control, run by launching with SKYDIVE_DIRECT_CHECK=1: goes home, opens search,
/// types and clears it, opens the app switcher and Control Center, and saves what the screen showed at each
/// step to Documents/direct-check*. It also
/// measures the microphone, which must stay live: iOS silences it for every app while the phone's screen is
/// streamed through the display service, which is why direct control takes screenshots instead.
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
                note("picture \(n): \(f.width)x\(f.height), app \(UIApplication.shared.applicationState == .active ? "in front" : "in background")")
                guard let provider = CGDataProvider(data: f.pixels as CFData),
                      let image = CGImage(width: f.width, height: f.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: f.stride,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                                          provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
                      let png = UIImage(cgImage: image).pngData() else { return }
                try png.write(to: URL.documentsDirectory.appending(path: "direct-check-\(n).png"))
            }
        }
        let mic = MicMeter()
        var size = CGSize.zero
        guard await step("connect", { let i = try await control.info(); size = CGSize(width: i.width, height: i.height) }) else { return }
        await shot(1)
        do { try mic.start() } catch { note("mic: FAILED \(error.localizedDescription)") }
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        note("mic with direct control: \(mic.take())")
        _ = await step("home") { try await control.home() }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        await shot(2)
        _ = await step("ten pictures in a row") { for _ in 0..<10 { _ = try await control.frame() } }
        let w = size.width, h = size.height
        _ = await step("swipe down") { try await control.path([[w / 2, h * 0.4, 0], [w / 2, h * 0.55, 0.15], [w / 2, h * 0.65, 0.3]]) }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        _ = await step("type") { try await control.type("Calc 11+22?") }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        await shot(3)
        // One more than was typed: in Search the first Backspace only drops the suggested completion.
        _ = await step("clear") { try await control.type(String(repeating: "\u{8}", count: 12)) }
        try? await Task.sleep(nanoseconds: 700_000_000)
        await shot(4)
        let accented = "Café über “ñ” €5…"
        _ = await step("accents") { try await control.type(accented) }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        await shot(7)
        _ = await step("clear the accents") { try await control.type(String(repeating: "\u{8}", count: accented.count + 1)) }
        // A key's other letters show only while the finger stays down on it.
        let key: [Double] = [w * 0.35, h * 0.7155, 0]
        _ = await step("hold a key") { try await control.touch([key], lift: false) }
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        await shot(8)
        _ = await step("let go of the key") { try await control.touch([key], lift: true) }
        try? await Task.sleep(nanoseconds: 300_000_000)
        _ = await step("clear the key") { try await control.type("\u{8}") }
        note("mic in the background: \(mic.take())")
        _ = await step("home again") { try await control.home() }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        _ = await step("app switcher") { _ = try await control.system(.recents) }
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        await shot(5)
        _ = await step("home from the switcher") { try await control.home() }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        if let swipe = SystemAction.controls.swipe(width: w, height: h) {
            _ = await step("control center") { try await control.path(swipe) }
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            await shot(6)
            _ = await step("home from control center") { try await control.home() }
        }
        _ = await step("volume up and back down") {
            _ = try await control.system(.volumeUp)
            try await Task.sleep(nanoseconds: 300_000_000)
            _ = try await control.system(.volumeDown)
        }
        control.close()
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        _ = mic.take()
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        note("mic after closing: \(mic.take())")
        mic.stop()
        note("done")
    }
}

/// How loud the microphone is, set up the way a call sets it up.
private final class MicMeter {
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var sum = 0.0
    private var count = 0
    private var peak: Float = 0

    func start() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker])
        try session.setActive(true)
        let input = engine.inputNode
        input.installTap(onBus: 0, bufferSize: 4096, format: input.outputFormat(forBus: 0)) { [self] buffer, _ in
            guard let samples = buffer.floatChannelData?[0] else { return }
            var s = 0.0
            var p: Float = 0
            for i in 0..<Int(buffer.frameLength) {
                s += Double(samples[i] * samples[i])
                p = max(p, abs(samples[i]))
            }
            lock.withLock {
                sum += s
                count += Int(buffer.frameLength)
                peak = max(peak, p)
            }
        }
        try engine.start()
    }

    /// The level since the last call. A silenced microphone reads as exact zeros.
    func take() -> String {
        let (s, n, p) = lock.withLock {
            defer { sum = 0; count = 0; peak = 0 }
            return (sum, count, peak)
        }
        guard n > 0 else { return "no audio arrived" }
        let db = 20 * log10(max((s / Double(n)).squareRoot(), 1e-7))
        return p == 0 ? "SILENCED (\(n) samples, all zero)" : "\(Int(db.rounded())) dBFS, peak \(String(format: "%.4f", p)) (\(n) samples)"
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
#endif
