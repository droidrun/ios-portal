import Security
import UIKit
import XCTest

/// The runner's HTTP routes: screen size, screenshots, touches, typing, keys and the home button.
/// Every request needs the token the runner and the app share.
final class Hands: @unchecked Sendable {
    let token: String
    /// Whether the app started this runner itself. It then also stops it.
    private let own: Bool
    private let stop: () -> Void
    private let scaling = DispatchQueue(label: "skydive-frames")

    init(token: String, own: Bool, stop: @escaping () -> Void) {
        self.token = token
        self.own = own
        self.stop = stop
    }

    /// One token per install of the runner, so the app keeps working across runner restarts.
    static func storedToken() -> String {
        let key = "runnerToken"
        if let saved = UserDefaults.standard.string(forKey: key), saved.count == 64 { return saved }
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let token = bytes.map { String(format: "%02x", $0) }.joined()
        UserDefaults.standard.set(token, forKey: key)
        return token
    }

    func handle(_ request: HTTPRequest, _ reply: @escaping (HTTPResponse) -> Void) {
        guard authorized(request) else { return reply(.text(401, "Unauthorized")) }
        let body = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
        switch (request.method, request.path) {
        case ("GET", "/info"):
            DispatchQueue.main.async { reply(.json(Self.info().merging(["own": self.own]) { $1 })) }
        case ("GET", "/frame"):
            DispatchQueue.main.async { self.frame(reply) }
        case ("POST", "/path"):
            guard let points = Self.points(body["points"]) else { return reply(.text(400, "Bad points")) }
            DispatchQueue.main.async { EventSynth.touchPath(points) { reply(Self.done($0)) } }
        case ("POST", "/type"):
            guard let text = body["text"] as? String, !text.isEmpty, text.count <= 8192 else { return reply(.text(400, "Bad text")) }
            DispatchQueue.main.async { EventSynth.typeText(text) { reply(Self.done($0)) } }
        case ("POST", "/key"):
            guard let name = body["key"] as? String, let key = Self.key(name) else { return reply(.text(400, "Unknown key")) }
            let mods = Self.modifiers(body["modifiers"] as? [String] ?? [])
            DispatchQueue.main.async { EventSynth.typeKey(key, modifiers: mods) { reply(Self.done($0)) } }
        case ("POST", "/home"):
            DispatchQueue.main.async {
                XCUIDevice.shared.press(.home)
                reply(.json(["ok": true]))
            }
        case ("POST", "/stop"):
            reply(.json(["ok": true]))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.stop() }
        default:
            reply(.text(404, "Not found"))
        }
    }

    private func authorized(_ request: HTTPRequest) -> Bool {
        let given = Array((request.headers["authorization"] ?? "").utf8)
        let wanted = Array("Bearer \(token)".utf8)
        guard given.count == wanted.count else { return false }
        return zip(given, wanted).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private static func done(_ error: Error?) -> HTTPResponse {
        error.map { .text(500, $0.localizedDescription) } ?? .json(["ok": true])
    }

    /// The screen in points, portrait, as touches address it. The runner's own UIScreen can be in a legacy
    /// size mode, so this asks SpringBoard.
    private static func info() -> [String: Any] {
        let size = XCUIApplication(bundleIdentifier: "com.apple.springboard").frame.size
        return ["width": min(size.width, size.height), "height": max(size.width, size.height)]
    }

    /// A screenshot scaled to the picture size, 540 on the short edge, as BGRA rows.
    private func frame(_ reply: @escaping (HTTPResponse) -> Void) {
        // Taken before the screenshot: the picture shows the screen no earlier than this.
        let at = Int64(clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
        guard let image = XCUIScreen.main.screenshot().image.cgImage else { return reply(.text(500, "No screenshot")) }
        scaling.async {
            let (w, h) = Self.pictureSize(image.width, image.height)
            let stride = w * 4
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: stride,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                  let data = ctx.data else { return reply(.text(500, "Couldn't scale the screenshot")) }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            reply(HTTPResponse(status: 200, headers: [
                "Content-Type": "application/octet-stream",
                "X-Width": String(w),
                "X-Height": String(h),
                "X-Stride": String(stride),
                "X-Capture-Ns": String(at),
            ], body: Data(bytes: data, count: stride * h)))
        }
    }

    /// 540 on the short edge, long edge even and close to the screen's aspect.
    static func pictureSize(_ width: Int, _ height: Int) -> (Int, Int) {
        let short = max(1, min(width, height))
        let long = 2 * (270 * max(width, height) / short)
        return width <= height ? (540, long) : (long, 540)
    }

    private static func points(_ raw: Any?) -> [[NSNumber]]? {
        guard let list = raw as? [[Any]], (1...512).contains(list.count) else { return nil }
        var out: [[NSNumber]] = []
        var lastT = 0.0
        for p in list {
            guard p.count == 3, let x = (p[0] as? NSNumber)?.doubleValue, let y = (p[1] as? NSNumber)?.doubleValue,
                  let t = (p[2] as? NSNumber)?.doubleValue, x.isFinite, y.isFinite, t >= lastT, t <= 15 else { return nil }
            lastT = t
            out.append([NSNumber(value: x), NSNumber(value: y), NSNumber(value: t)])
        }
        return out
    }

    private static let named: [String: XCUIKeyboardKey] = [
        "enter": .return, "backspace": .delete, "forward_delete": .forwardDelete, "escape": .escape, "tab": .tab,
        "space": .space, "up": .upArrow, "down": .downArrow, "left": .leftArrow, "right": .rightArrow,
        "home": .home, "end": .end, "page_up": .pageUp, "page_down": .pageDown,
        "f1": .F1, "f2": .F2, "f3": .F3, "f4": .F4, "f5": .F5, "f6": .F6,
        "f7": .F7, "f8": .F8, "f9": .F9, "f10": .F10, "f11": .F11, "f12": .F12,
    ]

    private static func key(_ name: String) -> String? {
        if let k = named[name] { return k.rawValue }
        return name.count == 1 ? name : nil
    }

    private static func modifiers(_ names: [String]) -> UInt {
        var flags: XCUIElement.KeyModifierFlags = []
        for name in names {
            switch name {
            case "cmd": flags.insert(.command)
            case "ctrl": flags.insert(.control)
            case "alt": flags.insert(.option)
            case "shift": flags.insert(.shift)
            default: break
            }
        }
        return flags.rawValue
    }
}
