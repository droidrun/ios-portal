#if !targetEnvironment(simulator)
import Foundation
import os
import UIKit

/// Controls this phone through its own iOS 27 developer services, with no runner and no Mac: the app reaches
/// them through its loopback VPN with a pairing file made once from a Mac (scripts/pair.sh).
final class DirectControl: ScreenControl, @unchecked Sendable {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// The pairing file scripts/pair.sh copies in. It gives control of this phone: never log or share it.
    static let pairingFile = URL.documentsDirectory.appending(path: "direct-pairing.plist")

    static var ready: Bool {
        if #available(iOS 27, *) { return FileManager.default.fileExists(atPath: pairingFile.path) }
        return false
    }

    private static let shortEdge = 540
    private static let staleNs: Int64 = 3_000_000_000
    private static let logger = Logger(subsystem: "com.mobilerun.skydive", category: "direct")

    let lostMessage = "Lost control of the screen"
    private let work = DispatchQueue(label: "com.mobilerun.skydive.direct")
    private let decoder = ScreenDecoder()
    private let points: CGSize
    private let pixels: CGSize
    private var session: OpaquePointer?
    private var opened = false

    @MainActor
    init() {
        points = UIScreen.main.bounds.size
        pixels = UIScreen.main.nativeBounds.size
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                               ofItemAtPath: Self.pairingFile.path)
        decoder.onBroken = { [weak self] in
            Self.logger.notice("Screen decoder reset; restarting the stream")
            Task { try? await self?.call { s, err, n in sd_refresh(s, err, n) } }
        }
        var file = Self.pairingFile
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? file.setResourceValues(values)
    }

    deinit {
        if let session { sd_close(session) }
    }

    func info() async throws -> RunnerClient.Info {
        try await open()
        return RunnerClient.Info(width: points.width, height: points.height)
    }

    func frame() async throws -> RunnerClient.Frame {
        for _ in 0..<20 {
            if let frame = decoder.frame(crop: pixels, shortEdge: Self.shortEdge, maxAgeNs: Self.staleNs) { return frame }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw Failure(errorDescription: "The screen stream stopped")
    }

    func path(_ points: [[Double]]) async throws {
        let stroke = points.compactMap { p -> SdPoint? in
            guard p.count >= 3 else { return nil }
            return SdPoint(x: unit(p[0], self.points.width), y: unit(p[1], self.points.height), at_ms: UInt32(max(0, p[2]) * 1000))
        }
        guard !stroke.isEmpty else { throw RunnerClient.Failure.rejected("No points") }
        try await call { s, err, n in stroke.withUnsafeBufferPointer { sd_stroke(s, $0.baseAddress, $0.count, err, n) } }
    }

    func type(_ text: String) async throws {
        // Keys are pressed as on a US hardware keyboard, which has none for other letters.
        guard let strokes = HidKeys.strokes(text) else {
            throw RunnerClient.Failure.rejected("Direct control can only type English letters, digits and symbols")
        }
        var events: [(UInt16, Bool)] = []
        for s in strokes {
            if s.shift { events.append((HidKeys.leftShift, true)) }
            events += [(s.usage, true), (s.usage, false)]
            if s.shift { events.append((HidKeys.leftShift, false)) }
        }
        try await press(events)
    }

    func key(_ name: String, modifiers: [String]) async throws {
        guard let held = HidKeys.chord(name, modifiers: modifiers) else {
            throw RunnerClient.Failure.rejected("Unknown key \(name)")
        }
        try await press(held.map { ($0, true) } + held.reversed().map { ($0, false) })
    }

    func home() async throws {
        try await call { s, err, n in sd_button(s, HidKeys.homePage, HidKeys.homeUsage, err, n) }
    }

    func close() {
        let session = session
        self.session = nil
        work.async {
            if let session { sd_close(session) }
        }
        Loopback.stop()
    }

    private func press(_ events: [(UInt16, Bool)]) async throws {
        try await call { s, err, n in
            for (usage, down) in events {
                let code = sd_key(s, usage, down, err, n)
                if code != 0 { return code }
                usleep(4_000)
            }
            return 0
        }
    }

    private func unit(_ value: Double, _ size: Double) -> UInt16 {
        UInt16(max(0, min(65535, (value / max(size, 1) * 65535).rounded())))
    }

    private func open() async throws {
        if opened { return }
        try await Loopback.start()
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            work.async { [self] in
                if session == nil {
                    session = sd_open(Loopback.address, Self.pairingFile.path, Unmanaged.passUnretained(self).toOpaque(), { ctx, data, len in
                        guard let ctx, let data, len > 0 else { return }
                        Unmanaged<DirectControl>.fromOpaque(ctx).takeUnretainedValue().decoder.push(Data(bytes: data, count: len))
                    }, { _, text in
                        guard let text else { return }
                        DirectControl.logger.notice("\(String(cString: text), privacy: .public)")
                    })
                }
                guard let session else { return c.resume(throwing: Failure(errorDescription: "Direct control couldn't start")) }
                var err = [CChar](repeating: 0, count: 256)
                if sd_connect(session, &err, err.count) == 0 {
                    opened = true
                    c.resume()
                } else {
                    Self.logger.error("Connect failed: \(String(cString: err), privacy: .public)")
                    c.resume(throwing: Failure(errorDescription: "Couldn't reach this iPhone's control services. Run scripts/pair.sh from your Mac again."))
                }
            }
        }
    }

    /// Runs one request on the work queue. The library reopens a dropped connection, so a failure is tried once more.
    private func call(_ body: @escaping (OpaquePointer, UnsafeMutablePointer<CChar>, Int) -> Int32) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            work.async { [self] in
                guard let session else { return c.resume(throwing: Failure(errorDescription: lostMessage)) }
                var err = [CChar](repeating: 0, count: 256)
                var code = body(session, &err, err.count)
                if code != 0 {
                    Self.logger.notice("Retrying after: \(String(cString: err), privacy: .public)")
                    code = body(session, &err, err.count)
                }
                if code == 0 { c.resume() } else { c.resume(throwing: Failure(errorDescription: String(cString: err))) }
            }
        }
    }
}
#endif
