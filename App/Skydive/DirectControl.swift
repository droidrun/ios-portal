#if !targetEnvironment(simulator)
import Foundation
import os
import UIKit

/// Controls this phone through its own iOS 27 developer services, with no runner and no Mac: the app reaches
/// them through its loopback VPN with a pairing file made once from a Mac (scripts/pair.sh).
/// The screen comes as screenshots. The services can stream it as video too, but while that stream runs iOS
/// silences every app's microphone, as it does for iPhone Mirroring.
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
    private static let logger = Logger(subsystem: "com.mobilerun.skydive", category: "direct")

    let lostMessage = "Lost control of the screen"
    private let work = DispatchQueue(label: "com.mobilerun.skydive.direct")
    /// Pictures take most of a second each, so they have their own queue and touches don't wait for them.
    private let pictures = DispatchQueue(label: "com.mobilerun.skydive.direct.pictures")
    private let points: CGSize
    private let lock = NSLock()
    private var held: OpaquePointer?
    private var session: OpaquePointer? {
        get { lock.withLock { held } }
        set { lock.withLock { held = newValue } }
    }
    private var opened = false
    /// Where a finger left down by `touch` is. Only read and set on `work`.
    private var finger: (x: UInt16, y: UInt16)?

    @MainActor
    init() {
        points = UIScreen.main.bounds.size
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                               ofItemAtPath: Self.pairingFile.path)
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
        guard let frame = try await frame(wanted: { _ in true }) else { throw Failure(errorDescription: "The screenshot couldn't be read") }
        return frame
    }

    func frame(wanted: (Int64) -> Bool) async throws -> RunnerClient.Frame? {
        let asked = uptimeNs()
        var png = Data()
        try await call(on: pictures) { s, err, n in
            var image: UnsafeMutablePointer<UInt8>?
            var length = 0
            let code = sd_screenshot(s, &image, &length, err, n)
            if code == 0, let image {
                png = Data(bytes: image, count: length)
                sd_free(image, length)
            }
            return code
        }
        // Stamped with when it was asked for, so the picture is never older than it claims.
        guard wanted(asked) else { return nil }
        guard let frame = ScreenPicture.decode(png, shortEdge: Self.shortEdge, captureNs: asked) else {
            throw Failure(errorDescription: "The screenshot couldn't be read")
        }
        return frame
    }

    func path(_ points: [[Double]]) async throws {
        let stroke = try stroke(points)
        try await call { [self] s, err, n in
            finger = nil
            return stroke.withUnsafeBufferPointer { sd_stroke(s, $0.baseAddress, $0.count, err, n) }
        }
    }

    let holdsTouches = true

    func touch(_ points: [[Double]], lift: Bool) async throws {
        let stroke = try stroke(points)
        let last = stroke[stroke.count - 1]
        try await call { [self] s, err, n in
            var code = stroke.withUnsafeBufferPointer { sd_drag(s, $0.baseAddress, $0.count, err, n) }
            if code == 0, lift { code = sd_touch(s, false, last.x, last.y, err, n) }
            if code == 0 { finger = lift ? nil : (last.x, last.y) }
            return code
        }
    }

    private func stroke(_ points: [[Double]]) throws -> [SdPoint] {
        let stroke = points.compactMap { p -> SdPoint? in
            guard p.count >= 3 else { return nil }
            return SdPoint(x: unit(p[0], self.points.width), y: unit(p[1], self.points.height), at_ms: UInt32(max(0, p[2]) * 1000))
        }
        if stroke.isEmpty { throw RunnerClient.Failure.rejected("No points") }
        return stroke
    }

    func pastes(_ text: String) -> Bool { HidKeys.strokes(text) == nil }

    func type(_ text: String) async throws {
        // Keys are pressed as on a US hardware keyboard, which has none for other scripts or emoji.
        guard let strokes = HidKeys.strokes(text) else { return try await paste(text) }
        var events: [(UInt16, Bool)] = []
        for s in strokes {
            let held = (s.option ? [HidKeys.leftAlt] : []) + (s.shift ? [HidKeys.leftShift] : [])
            events += held.map { ($0, true) } + [(s.usage, true), (s.usage, false)] + held.reversed().map { ($0, false) }
        }
        try await press(events)
    }

    /// Puts `text` on the clipboard, in place of what the user had copied, and presses Cmd+V. iOS may ask
    /// whether to allow the paste; the wait lets that show before anything else is pressed.
    private func paste(_ text: String) async throws {
        let text = text.replacingOccurrences(of: "\u{8}", with: "")
        try await call { s, err, n in text.withCString { sd_copy(s, $0, err, n) } }
        try await Task.sleep(nanoseconds: 150_000_000)
        try await key("v", modifiers: ["cmd"])
        try await Task.sleep(nanoseconds: 600_000_000)
    }

    func key(_ name: String, modifiers: [String]) async throws {
        guard let held = HidKeys.chord(name, modifiers: modifiers) else {
            throw RunnerClient.Failure.rejected("Unknown key \(name)")
        }
        try await press(held.map { ($0, true) } + held.reversed().map { ($0, false) })
    }

    func home() async throws {
        try await button(HidKeys.homeButton)
    }

    func system(_ action: SystemAction) async throws -> Bool {
        switch action {
        case .home:
            try await home()
        case .recents:
            // Two presses of Home, as on a phone with that button: a swipe up from the bottom edge, like the
            // Mac shortcuts for it, does nothing when it comes from here.
            try await button(HidKeys.homeButton, times: 2)
        case .volumeUp:
            try await button(HidKeys.volumeUpButton)
        case .volumeDown:
            try await button(HidKeys.volumeDownButton)
        case .back, .spotlight, .notifications, .controls:
            return false
        }
        return true
    }

    func stayAwake() async throws {
        // A touch report with no finger down: the phone takes it for activity and no app sees a touch.
        // It would lift a finger that is down, and that finger is activity already.
        try await call { [self] s, err, n in finger == nil ? sd_touch(s, false, 32768, 32768, err, n) : 0 }
    }

    private func button(_ usage: UInt16, times: UInt32 = 1) async throws {
        try await call { s, err, n in sd_button(s, HidKeys.buttonPage, usage, times, err, n) }
    }

    func close() {
        let session = session
        self.session = nil
        Loopback.stop()
        work.async { [self, pictures] in
            // A picture still being fetched uses the session, so it has to finish first.
            pictures.sync {}
            guard let session else { return }
            if let finger { _ = sd_touch(session, false, finger.x, finger.y, nil, 0) }
            finger = nil
            sd_close(session)
        }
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
                    session = sd_open(Loopback.address, Self.pairingFile.path, nil, { _, text in
                        guard let text else { return }
                        DirectControl.logger.notice("\(String(cString: text), privacy: .public)")
                    })
                }
                guard let session else { return c.resume(throwing: Failure(errorDescription: "Direct control couldn't start")) }
                var err = [CChar](repeating: 0, count: 1024)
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

    /// Runs one request on a queue. The library reopens a dropped connection, so a failure is tried once more.
    private func call(on queue: DispatchQueue? = nil, _ body: @escaping (OpaquePointer, UnsafeMutablePointer<CChar>, Int) -> Int32) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            (queue ?? work).async { [self] in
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
