#if !targetEnvironment(simulator)
import Foundation
import os
import UIKit

/// Controls this phone through its own developer services, with no Mac: the app reaches them through its
/// loopback VPN with a pairing file made once, on the phone from iOS 27 (`PhonePairing`), else from a Mac
/// (scripts/pair.sh).
/// It touches the screen and doesn't see it: the services' screenshots take most of a second each, and while
/// they stream the screen as video iOS silences every app's microphone, as it does for iPhone Mirroring.
/// The user shares the screen with the app instead (`ScreenFeed`).
final class DirectControl: ScreenControl, @unchecked Sendable {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// The phone's services didn't take the connection.
    private struct Refused: LocalizedError {
        let errorDescription: String?
    }

    /// The pairing file `PhonePairing` saves or scripts/pair.sh copies in. It gives control of this phone: never
    /// log or share it.
    static let pairingFile = URL.documentsDirectory.appending(path: "direct-pairing.plist")

    static var ready: Bool { FileManager.default.fileExists(atPath: pairingFile.path) }

    private static let logger = Logger(subsystem: "com.mobilerun.autopilot", category: "direct")

    let lostMessage = "Lost control of the screen"
    private let work = DispatchQueue(label: "com.mobilerun.autopilot.direct")
    private let points: CGSize
    private let lock = NSLock()
    private var held: OpaquePointer?
    private var session: OpaquePointer? { lock.withLock { held } }
    private var opened = false
    /// It connects without a network (`prepareOffline`).
    private var offline = false
    /// Under `lock`: whether `held` is still being connected, and whether `close` was called.
    private var connecting = false
    private var closed = false
    /// Counts interruptions, under `lock`: keys still being sent stop once it moves on.
    private var interruptions = 0
    /// Where a finger left down by `touch` is. Only read and set on `work`.
    private var finger: (x: UInt16, y: UInt16)?

    /// Keeps the pairing file out of backups and unreadable until the phone was unlocked once.
    static func guardPairingFile() {
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                               ofItemAtPath: pairingFile.path)
        var file = pairingFile
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? file.setResourceValues(values)
    }

    @MainActor
    init() {
        points = UIScreen.main.bounds.size
    }

    deinit {
        if let session { sd_close(session) }
    }

    /// The session, now owned by the caller, which must close it.
    private func takeSession() -> OpaquePointer? {
        lock.withLock {
            defer { held = nil }
            return held
        }
    }

    func info() async throws -> RunnerClient.Info {
        try await open()
        return RunnerClient.Info(width: points.width, height: points.height)
    }

    /// Brings the VPN up now, while there is still a network, and leaves it up.
    func prepareOffline() async throws {
        try await Loopback.start()
        offline = true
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
            // A lift only moves a finger that is down: on a connection opened since the press it must not
            // put one down.
            let code = stroke.withUnsafeBufferPointer {
                lift ? sd_lift(s, $0.baseAddress, $0.count, err, n) : sd_drag(s, $0.baseAddress, $0.count, err, n)
            }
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
        // Interrupted meanwhile: the text stays on the clipboard and out of the app.
        try Task.checkCancellation()
        try await key("v", modifiers: ["cmd"])
        // The text is in: an interruption from here on only cuts the wait short.
        try? await Task.sleep(nanoseconds: 600_000_000)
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

    func interrupted() {
        lock.withLock { interruptions += 1 }
    }

    func close() {
        interrupted()
        let session = lock.withLock { () -> OpaquePointer? in
            closed = true
            defer { held = nil }
            // Connecting takes up to a minute while the disk image loads, and the next session waits for it.
            if connecting, let held { sd_cancel(held) }
            return held
        }
        Loopback.stop()
        work.async { [self] in
            guard let session else { return }
            if let finger { _ = sd_touch(session, false, finger.x, finger.y, nil, 0) }
            finger = nil
            sd_close(session)
        }
    }

    private func press(_ events: [(UInt16, Bool)]) async throws {
        let at = lock.withLock { interruptions }
        // A second try starts over, which would type again whatever already reached the phone.
        var sent = 0
        var cut = false
        try await call { [self] s, err, n in
            if sent > 0 { return -1 }
            var keysDown = 0
            for (usage, down) in events {
                // Interrupted: once no key is down, the rest stays untyped.
                if keysDown == 0, lock.withLock({ interruptions }) != at {
                    cut = true
                    return 0
                }
                let code = sd_key(s, usage, down, err, n)
                if code != 0 { return code }
                sent += 1
                keysDown += down ? 1 : -1
                usleep(4_000)
            }
            return 0
        }
        if cut { throw sent > 0 ? RunnerClient.Failure.partial("Interrupted while typing") : CancellationError() }
    }

    private func unit(_ value: Double, _ size: Double) -> UInt16 {
        UInt16(max(0, min(65535, (value / max(size, 1) * 65535).rounded())))
    }

    private func open() async throws {
        if opened { return }
        if offline { return try await openOffline() }
        try await Loopback.start()
        // The disk image is downloaded only once the phone turns out to have none loaded.
        if try await connect(image: DiskImage.downloaded?.path) { return }
        let image: URL
        do {
            image = try await DiskImage.download()
        } catch {
            throw Failure(errorDescription: "Couldn't load the developer disk image: \(error.localizedDescription).")
        }
        _ = try await connect(image: image.path)
    }

    /// Loads no disk image: Apple signs each load, over the internet. The phone may still count as on the
    /// network it just left, so a refused connection is tried again.
    private func openOffline() async throws {
        if !(await Loopback.isUp()) { try await Loopback.start() }
        var tries = 0
        while true {
            tries += 1
            do {
                if try await connect(image: nil) { return }
                throw Failure(errorDescription: "Join Wi-Fi and start a session there once: this iPhone has to load the developer disk image first.")
            } catch let refused as Refused where tries < 3 {
                Self.logger.notice("Trying again without a network: \(refused.localizedDescription, privacy: .public)")
                try await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    /// Connects in a new session, which loads the disk image at `image` if the phone has none. False when the
    /// phone has none and `image` is nil.
    private func connect(image: String?) async throws -> Bool {
        let port = await PairingPort.find()
        Self.logger.notice("Pairing service port: \(port.map(String.init) ?? "not found", privacy: .public)")
        return try await connect(port: port, image: image)
    }

    private func connect(port: UInt16?, image: String?) async throws -> Bool {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Bool, Error>) in
            work.async { [self] in
                if let old = takeSession() { sd_close(old) }
                let new = sd_open(Loopback.address, port ?? 0, Self.pairingFile.path, image, nil, { _, text in
                    guard let text else { return }
                    DirectControl.logger.notice("\(String(cString: text), privacy: .public)")
                })
                guard let new else { return c.resume(throwing: Failure(errorDescription: "Direct control couldn't start")) }
                let wanted = lock.withLock {
                    if !closed { (held, connecting) = (new, true) }
                    return !closed
                }
                // Closed meanwhile: nothing would close a connection made now.
                guard wanted else {
                    sd_close(new)
                    return c.resume(throwing: CancellationError())
                }
                var err = [CChar](repeating: 0, count: 1024)
                let code = sd_connect(new, &err, err.count)
                let cut = lock.withLock {
                    connecting = false
                    return closed
                }
                if cut { return c.resume(throwing: CancellationError()) }
                if code == 0 {
                    opened = true
                    c.resume(returning: true)
                } else {
                    let why = String(cString: err)
                    Self.logger.error("Connect failed: \(why, privacy: .public)")
                    if image == nil && why.contains("disk image isn't loaded") { return c.resume(returning: false) }
                    if why.contains("disk image") || why.hasPrefix("image mounter") {
                        return c.resume(throwing: Failure(errorDescription: "This iPhone didn't load the developer disk image. Try again, and check the internet connection if it keeps failing."))
                    }
                    let again = PhonePairing.available ? "Pair this iPhone again in Skydive options." : "Run scripts/pair.sh from your Mac again."
                    c.resume(throwing: Refused(errorDescription: "Couldn't reach this iPhone's control services. \(again)"))
                }
            }
        }
    }

    /// Runs one request, in order. The library reopens a dropped connection, so a failure is tried once more,
    /// unless part of the request may have reached the phone: that one fails, and the session carries on.
    private func call(_ body: @escaping (OpaquePointer, UnsafeMutablePointer<CChar>, Int) -> Int32) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            work.async { [self] in
                guard let session else { return c.resume(throwing: Failure(errorDescription: lostMessage)) }
                var err = [CChar](repeating: 0, count: 256)
                var code = body(session, &err, err.count)
                if code == -1 {
                    Self.logger.notice("Retrying after: \(String(cString: err), privacy: .public)")
                    code = body(session, &err, err.count)
                }
                switch code {
                case 0: c.resume()
                case -2: c.resume(throwing: RunnerClient.Failure.partial(String(cString: err)))
                default: c.resume(throwing: Failure(errorDescription: String(cString: err)))
                }
            }
        }
    }
}
#endif
