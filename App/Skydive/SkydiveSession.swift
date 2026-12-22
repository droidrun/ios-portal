import Foundation

enum Outcome {
    case done, refused, invalid
    /// Done from the clipboard. iOS may be asking the user to allow it, so what comes next needs a new picture.
    case pasted
    /// Failed after part of it may have reached the screen, so what comes next needs a new picture.
    case partial
}

/// What the session needs from the phone. Completions must come back on the session's thread.
@MainActor
protocol SkydiveDevice: AnyObject {
    var width: Int { get }
    var height: Int { get }
    func canControl() -> Bool
    func tap(_ x: Float, _ y: Float, holdMs: Int64, done: @escaping (Outcome) -> Void)
    func touchDown(_ x: Float, _ y: Float, done: @escaping (Outcome) -> Void)
    func touchMove(_ x: Float, _ y: Float, done: @escaping (Outcome) -> Void)
    func touchUp(done: @escaping (Outcome) -> Void)
    /// ChatGPT asked to wait this long with the press held.
    func touchPaused(_ ms: Int64)
    func touchCancel()
    func swipe(_ x1: Float, _ y1: Float, _ x2: Float, _ y2: Float, done: @escaping (Outcome) -> Void)
    func type(_ text: String, done: @escaping (Outcome) -> Void)
    func key(_ chord: KeyChord, done: @escaping (Outcome) -> Void)
    /// Shows a note to the user. An empty text takes the note down.
    func banner(_ text: String)
    /// The session moved on: input queued for the old turn must not reach the screen.
    func interrupted()
}

@MainActor
protocol SkydiveLink: AnyObject {
    func send(_ message: JSON) -> Bool
    func activated()
    func ended(_ message: String?, accessDenied: Bool)
    func nowNs() -> Int64
    func after(_ ms: Int64, _ block: @escaping () -> Void) -> () -> Void
    /// Ask for a new picture of the screen as soon as possible.
    func wantFrame()
    /// Words ChatGPT shows the user, for reading aloud.
    func reply(_ text: String)
    /// ChatGPT started a new answer: its first output after a typed instruction (`typed`), or its first
    /// words after a quiet spell, which in voice mode is how an answer to something the user said begins.
    func answering(typed: Bool)
    func log(_ line: String)
}

/// One Skydive conversation over the data channel: receipts, command updates and their results.
/// Ready commands run one at a time in arrival order; each gets exactly one result. Single-threaded.
@MainActor
final class SkydiveSession {
    enum Status {
        case succeeded, skipped, failed

        var wire: String {
            switch self {
            case .succeeded: return "succeeded"
            case .skipped: return "skipped"
            case .failed: return "failed"
            }
        }

        var code: String? {
            switch self {
            case .succeeded: return nil
            case .skipped: return "stale_context"
            case .failed: return "invalid_command"
            }
        }
    }

    static let handshakeMs: Int64 = 15_000
    /// Silence from ChatGPT that separates one answer from the next.
    static let answerGapMs: Int64 = 2_000
    static let holdLimitMs: Int64 = 10_000
    /// The server turns down a message with 46 results; it has taken messages with 25.
    static let resultsPerMessage = 16
    /// It also turns down messages while too many earlier ones wait for its receipt, so results that follow
    /// closely go out together.
    static let resultsGapMs: Int64 = 25
    static let tapMs: Int64 = 45
    static let longPressMs: Int64 = 600
    static let doubleTapGapNs: Int64 = 60_000_000
    static let doubleTapLimitNs: Int64 = 220_000_000
    static let frameAfterInputMs: Int64 = 70
    static let resultAfterInputMs: Int64 = 130
    static let safetyBanner = "ChatGPT is double-checking this step…"
    private static let loggedFields: Set<String> = ["x", "y", "button", "dx", "dy", "duration_ms", "ms", "gesture", "tool", "color", "size", "name",
                                                    "at", "from", "to", "style"]
    private static let terminalTypes: Set<String> = ["computer.stop", "computer.hangup"]
    private static let drawingTypes: Set<String> = ["computer.ink", "computer.line", "computer.rect", "computer.fill"]
    private static let keyTypes: Set<String> = ["computer.press", "computer.hotkey", "computer.hold", "computer.release"]

    private struct Ready {
        let id: String
        let stamp: Int64?
        let command: JSON
        let epoch: Int
    }

    private struct Preview {
        let type: String
        let epoch: Int
    }

    private struct Pending {
        let eventId: String
        let submissionId: String
        let cancel: () -> Void
    }

    private final class Held {
        let anchor: Pictures.Picture
        var x: Float
        var y: Float
        let cancel: () -> Void

        init(anchor: Pictures.Picture, x: Float, y: Float, cancel: @escaping () -> Void) {
            self.anchor = anchor
            self.x = x
            self.y = y
            self.cancel = cancel
        }
    }

    private final class Tap {
        let stamp: Int64
        let x: Float
        let y: Float
        let endNs: Int64
        var paired = false

        init(stamp: Int64, x: Float, y: Float, endNs: Int64) {
            self.stamp = stamp
            self.x = x
            self.y = y
            self.endNs = endNs
        }
    }

    private let voice: Bool
    private let sessionId: String
    private let pictures: Pictures
    private let device: SkydiveDevice
    private let link: SkydiveLink
    /// Where ChatGPT's drawings go. Without one they are refused.
    private let drawing: Drawing?
    private let newId: () -> String

    private(set) var active = false
    private(set) var closed = false
    private var created = false
    private var initialText: String?
    private var pending: Pending?
    private var lastBatch: Int64?
    private var previews: [String: Preview] = [:]
    private var finished = Set<String>()
    private var queue: [Ready] = []
    private var running = false
    private var epoch = 0
    private var safetyCheck: String?
    private var pointerX = Float.nan
    private var pointerY = Float.nan
    private var held: Held?
    private var outbox: [JSON] = []
    private var lastResultsNs: Int64?
    private var laterFlush: (() -> Void)?
    private var batching = 0
    private var modifiers: [String] = []
    private var modifierBudget: (() -> Void)?
    private var chainStamp: Int64?
    private var lastTap: Tap?
    private var movedSinceTap = false
    private var scrolled = Set<Int64>()
    private var sleeping: (cancel: () -> Void, done: (Status) -> Void)?
    private var handshake: (() -> Void)?
    private var awaitingAnswer = false
    private var lastOutputNs: Int64?
    private var afterQuiet = false

    private var hasPointer: Bool { !pointerX.isNaN }

    init(voice: Bool, sessionId: String, pictures: Pictures, device: SkydiveDevice, link: SkydiveLink,
         drawing: Drawing? = nil, newId: @escaping () -> String = { UUID().uuidString.lowercased() }) {
        self.voice = voice
        self.sessionId = sessionId
        self.pictures = pictures
        self.device = device
        self.link = link
        self.drawing = drawing
        self.newId = newId
    }

    /// Starts the handshake. A typed session sends `text` once the server says hello.
    func start(_ text: String?) {
        let t = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        initialText = (t?.isEmpty ?? true) ? nil : t
        handshake = link.after(Self.handshakeMs) { [self] in end("ChatGPT didn't respond", accessDenied: false) }
    }

    func onMessage(_ text: String) {
        if closed { return }
        if text.utf16.count > 65_536 { return end("ChatGPT sent an oversized message", accessDenied: false) }
        guard let m = Json.parse(text) else { return link.log("Unreadable message") }
        let type = m.str("type")
        switch type {
        case "session.created": onCreated(m)
        case "input.accepted": onReceipt(m)
        case "computer.commands": onCommands(m)
        case "computer.label.updated": onLabel(m)
        case "computer.safety.started":
            safetyCheck = m.str("check_id")
            interrupt("safety check")
            device.banner(Self.safetyBanner)
        case "computer.safety.finished":
            safetyCheck = nil
            device.banner("")
            let outcome = m.str("outcome")
            if outcome != "allowed" {
                end(outcome == "blocked" ? "ChatGPT stopped for safety" : "ChatGPT's safety check didn't pass", accessDenied: false)
            }
        case "tool.call":
            _ = link.send([
                "type": "tool.result.submit",
                "call_id": m.str("call_id"),
                "status": "failed",
                "output": "No such tool on this device.",
                "event_id": newId(),
            ])
        case "error": onError(m)
        case "closed", "session.closed":
            link.log("Server closed: \(m.str("reason"))")
            finish(nil, accessDenied: false, sendClose: false)
        case "telemetry.frame": break
        default: link.log("Ignored event \(type)")
        }
    }

    /// A typed instruction: the first one, or steering while the session runs.
    @discardableResult
    func say(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if closed || !created || pending != nil || t.isEmpty || t.count > 8192 { return false }
        let eventId = newId()
        let submissionId = newId()
        let sent = link.send([
            "type": "input.text.append",
            "source": "typed",
            "text": t,
            "event_id": eventId,
            "submission_id": submissionId,
        ])
        if !sent { return false }
        awaitingAnswer = true
        pending = Pending(eventId: eventId, submissionId: submissionId,
                          cancel: link.after(Self.handshakeMs) { [self] in end("ChatGPT didn't receive the message", accessDenied: false) })
        if active { interrupt("new instruction") }
        return true
    }

    /// The screen changed shape (rotation): earlier pictures show something else.
    func windowChanged() {
        if closed { return }
        pictures.newGeneration()
        drawing?.clear()
        interrupt("window changed")
    }

    /// Starts ChatGPT from the home screen. Pictures from before it are out of date, as after any input.
    func goHome() {
        if closed { return }
        pictures.inputDone(link.nowNs())
        device.key(KeyChord(key: "go_home")) { [self] in settled($0) { _ in } }
    }

    func stop() { finish(nil, accessDenied: false, sendClose: true) }

    func end(_ message: String?, accessDenied: Bool) { finish(message, accessDenied: accessDenied, sendClose: true) }

    private func finish(_ message: String?, accessDenied: Bool, sendClose: Bool) {
        if closed { return }
        interrupt("session end")
        flush(all: true)
        laterFlush?()
        laterFlush = nil
        closed = true
        handshake?()
        handshake = nil
        pending?.cancel()
        if sendClose && (active || pending != nil) { _ = link.send(["type": "session.close", "event_id": newId()]) }
        pending = nil
        link.ended(message, accessDenied: accessDenied)
    }

    private func onCreated(_ m: JSON) {
        if m.obj("session")?.str("id") != sessionId { link.log("Session id differs from the answer") }
        created = true
        if voice || initialText == nil {
            activate()
        } else if !say(initialText!) {
            end("Couldn't send the task", accessDenied: false)
        }
    }

    private func activate() {
        if active { return }
        active = true
        handshake?()
        handshake = nil
        link.activated()
    }

    private func onReceipt(_ m: JSON) {
        guard let p = pending, m.str("client_event_id") == p.eventId else { return }
        let sub = m["submission_id"]
        if let sub, !(sub is NSNull), Json.describe(sub) != p.submissionId { return }
        p.cancel()
        pending = nil
        activate()
    }

    /// Output from ChatGPT. Spoken requests aren't announced, so a new answer shows only as words after quiet.
    private func output() {
        let now = link.nowNs()
        if let last = lastOutputNs, now - last >= Self.answerGapMs * 1_000_000 { afterQuiet = true }
        lastOutputNs = now
        // Output that arrives before the typed instruction's receipt belongs to the old request.
        if awaitingAnswer && pending == nil {
            awaitingAnswer = false
            afterQuiet = false
            link.answering(typed: true)
        }
    }

    /// Taps after a pause are the same task going on; words after one may answer something the user said.
    private func reply(_ text: String) {
        if afterQuiet {
            afterQuiet = false
            link.answering(typed: false)
        }
        link.reply(text)
    }

    private func onLabel(_ m: JSON) {
        output()
        if safetyCheck != nil || pending != nil { return }
        let raw = m.obj("label")?.str("text") ?? (m["label"] as? String) ?? m.str("text")
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty || text.count > 8192 { return }
        device.banner(text)
        reply(text)
    }

    private func onError(_ m: JSON) {
        let error = m.obj("error")
        let code = error?.str("code") ?? m.str("code")
        let message = error?.str("message") ?? m.str("message")
        // Its own words say what it objected to.
        link.log("Server error \(code): \(message.prefix(200))")
        // Once a session runs, an error turns down one message or drops what ChatGPT had planned, and ChatGPT
        // looks again. The server closes a session itself when it is over. A refused instruction still ends it.
        let named = error?.str("client_event_id") ?? m.str("client_event_id")
        if active, pending.map({ $0.eventId != named }) ?? true {
            interrupt("server error")
            pump()
            return
        }
        let early = !active && pending == nil
        let words = "\(code) \(message)".replacingOccurrences(of: "[^A-Za-z']+", with: " ", options: .regularExpression)
        let denied = early && Signaling.deniesAccess(words)
        let shown: String
        if denied {
            shown = "This ChatGPT account doesn't have Skydive"
        } else if code.range(of: "^[a-z_]{1,40}$", options: .regularExpression) != nil {
            shown = "ChatGPT ended the session (\(code))"
        } else {
            shown = "ChatGPT ended the session"
        }
        end(shown, accessDenied: denied)
    }

    private func onCommands(_ m: JSON) {
        let seq = m.int64("batch_seq", -1)
        if let last = lastBatch, seq != last + 1 { link.log("Batch \(seq) after \(last)") }
        lastBatch = seq
        guard let updates = m.arr("updates") else { return }
        let list = updates.prefix(128).map { $0 as? JSON }
        if !list.isEmpty { output() }
        // A turn's end runs after the commands before it in its batch, but nothing queued earlier.
        let ending = list.contains { u in
            guard let u, u.str("op") == "ready" else { return false }
            return Self.terminalTypes.contains(u.obj("command")?.str("type") ?? "")
        }
        if ending && (running || !queue.isEmpty) { interrupt("turn ending") }
        var stopped = false
        for case let u? in list {
            let id = u.str("command_id")
            if id.isEmpty || id.count > 256 { continue }
            switch u.str("op") {
            case "begin":
                if !finished.contains(id) { previews[id] = Preview(type: u.str("command_type"), epoch: epoch) }
            case "cancelled":
                finished.insert(id)
                if let p = previews.removeValue(forKey: id), breaksSequence(p.type) { interrupt("cancelled \(p.type)") }
            case "ready":
                if !finished.insert(id).inserted {
                    link.log("Repeated ready \(id)")
                    continue
                }
                let p = previews.removeValue(forKey: id)
                guard let command = u.obj("command") else {
                    result(id, .failed)
                    continue
                }
                let terminal = Self.terminalTypes.contains(command.str("type"))
                let stamp: Int64? = u.has("input_video_capture_ntp_ms") ? u.int64("input_video_capture_ntp_ms", 0) : nil
                let at: Int
                if stopped || (safetyCheck != nil && !terminal) {
                    at = -1
                } else if let p, p.epoch < epoch {
                    at = p.epoch
                } else {
                    at = epoch
                }
                queue.append(Ready(id: id, stamp: stamp, command: command, epoch: at))
                if terminal { stopped = true }
            default:
                break
            }
        }
        if finished.count > 65_536 { finished.removeAll() }
        pump()
    }

    private func breaksSequence(_ type: String) -> Bool {
        switch type {
        case "", "computer.move", "computer.drag", "computer.release": return true
        case "computer.hold", "computer.press", "computer.hotkey", "computer.sleep": return !modifiers.isEmpty || chainStamp != nil
        default: return false
        }
    }

    private func terminal(_ id: String, _ type: String) {
        if type == "computer.stop" && voice {
            interrupt("turn ended")
            pictures.inputDone(link.nowNs())
            result(id, .succeeded)
            return
        }
        interrupt("hang up")
        result(id, .succeeded)
        finish(nil, accessDenied: false, sendClose: true)
    }

    private func pump() {
        batch {
            while !running && !closed {
                guard !queue.isEmpty else { return }
                let r = queue.removeFirst()
                let type = r.command.str("type")
                if Self.terminalTypes.contains(type) && r.epoch >= 0 {
                    terminal(r.id, type)
                    continue
                }
                if r.epoch < epoch || pending != nil || safetyCheck != nil {
                    endRuns()
                    result(r.id, .skipped)
                    continue
                }
                running = true
                let runEpoch = epoch
                execute(r) { [self] status in
                    running = false
                    if closed { return }
                    batch {
                        result(r.id, status)
                        log(r, status)
                        if status != .succeeded {
                            lastTap = nil
                            if !Self.draws(r.command) { endRuns() }
                        }
                        // Nothing later depends on a drawing, so a refused one doesn't stop what follows it.
                        if status == .failed && epoch == runEpoch && !Self.draws(r.command) {
                            interrupt("failed \(type)")
                        }
                        pump()
                    }
                }
            }
        }
    }

    /// Taps and keys planned ahead run on only while none before them was left out.
    private func endRuns() {
        pictures.endBurst()
        chainStamp = nil
    }

    /// Whether a command only draws. ChatGPT keeps adding kinds, and all of them say how the drawing looks.
    private static func draws(_ c: JSON) -> Bool {
        let type = c.str("type")
        return drawingTypes.contains(type) || (c["style"] != nil && type != "computer.label")
    }

    private func log(_ r: Ready, _ status: Status) {
        let c = r.command
        // Text and single characters can be private: log only their length. A longer key is a key's name.
        let detail = c.keys.filter { $0 != "type" && $0 != "points" }.sorted().map { key -> String in
            let v = Json.describe(c[key])
            let shown = Self.loggedFields.contains(key) || (key == "key" && v.count > 1)
            return shown ? "\(key)=\(v.prefix(80))" : "\(key)=<\(v.count)>"
        }.joined(separator: " ")
        link.log("\(c.str("type")) \(detail) -> \(status.wire)")
    }

    private func result(_ id: String, _ status: Status) {
        var r: JSON = ["command_id": id, "status": status.wire]
        if let code = status.code { r["code"] = code }
        outbox.append(r)
        if batching == 0 { flush() }
    }

    /// Results that come up together go out as one message: ChatGPT ends a session that sends too many at once.
    private func batch(_ block: () -> Void) {
        batching += 1
        block()
        batching -= 1
        if batching == 0 { flush() }
    }

    private func flush(all: Bool = false) {
        while !outbox.isEmpty {
            if !all, let last = lastResultsNs {
                let wait = Self.resultsGapMs * 1_000_000 - (link.nowNs() - last)
                if wait > 0 {
                    if laterFlush == nil {
                        laterFlush = link.after(wait / 1_000_000 + 1) { [self] in
                            laterFlush = nil
                            if !closed { flush() }
                        }
                    }
                    return
                }
            }
            let part = Array(outbox.prefix(Self.resultsPerMessage))
            outbox.removeFirst(part.count)
            if part.count > 1 { link.log("\(part.count) results in one message") }
            _ = link.send([
                "type": "computer.command.results",
                "results": part,
                "held_modifiers": [Any](),
                "event_id": newId(),
            ])
            lastResultsNs = link.nowNs()
        }
    }

    private func interrupt(_ reason: String) {
        epoch += 1
        pictures.endBurst()
        device.interrupted()
        link.log("Interrupt: \(reason)")
        modifiers.removeAll()
        modifierBudget?()
        modifierBudget = nil
        if let s = sleeping {
            sleeping = nil
            s.cancel()
            s.done(.skipped)
        }
        letGo()
        // Also lets go of a press still on its way, before its result reached the session.
        device.touchCancel()
        chainStamp = nil
        lastTap = nil
        pointerX = .nan
        pointerY = .nan
    }

    /// Lifts the finger a press holds down. What it did to the screen is in no picture yet.
    private func letGo() {
        guard let h = held else { return }
        h.cancel()
        held = nil
        device.touchCancel()
        pictures.inputDone(link.nowNs())
    }

    // MARK: - Commands

    private func execute(_ r: Ready, _ done: @escaping (Status) -> Void) {
        let c = r.command
        let type = c.str("type")
        let picture = r.stamp.flatMap { pictures.find($0) }
        if held != nil, type != "computer.move" && type != "computer.sleep" && type != "computer.release" {
            letGo()
            return done(.failed)
        }
        if !modifiers.isEmpty && !Self.keyTypes.contains(type) && type != "computer.sleep" { return done(.failed) }
        switch type {
        case "computer.move": move(r, picture, done)
        case "computer.click": click(r, picture, done)
        case "computer.double_click": doubleClick(r, picture, done)
        case "computer.drag": press(r, picture, done)
        case "computer.release": release(r, picture, done)
        case "computer.scroll": scroll(r, picture, done)
        case "computer.text": text(r, picture, done)
        case "computer.press", "computer.hotkey": key(r, picture, done)
        case "computer.hold": hold(r, picture, done)
        case "computer.sleep", "computer.wait": sleep(c, done)
        case "computer.label":
            let text = c.str("text").trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty || text.count > 8192 { return done(.failed) }
            device.banner(text)
            reply(text)
            // Words that belong to a drawing, such as those on a card. Alone they are only a reply.
            if let drawing, !drawing.marks.isEmpty, let p = picture ?? pictures.newest(), let at = point(c["at"], p) {
                let color = Drawing.color(c.obj("style")?.str("color") ?? "") ?? .white
                add(.text(text, at: at, color, size: 16 * scale(p), bubble: false), p)
            }
            done(.succeeded)
        case "computer.annotations.clear", "computer.clear":
            drawing?.clear()
            done(.succeeded)
        case _ where Self.drawingTypes.contains(type): done(draw(c, picture ?? pictures.newest()))
        default: done(.failed)
        }
    }

    // MARK: - Drawing

    private func draw(_ c: JSON, _ p: Pictures.Picture?) -> Status {
        guard let drawing else { return .failed }
        let style = c.obj("style") ?? [:]
        let tool = c.str("tool")
        let color = [c.str("color"), style.str("color"), style.str("stroke")].lazy.compactMap(Drawing.color).first
        let size = [c.num("size"), style.num("width"), style.num("stroke_width")].lazy.compactMap { $0 }.first { $0 > 0 }.map { CGFloat($0) }
        func width(_ normal: CGFloat, _ range: ClosedRange<CGFloat>, _ p: Pictures.Picture) -> CGFloat {
            min(max(size ?? normal, range.lowerBound), range.upperBound) * scale(p)
        }
        if c.str("type") != "computer.ink" {
            guard let p else { return .skipped }
            guard let from = point(c["from"], p), let to = point(c["to"], p) else { return .failed }
            if c.str("type") == "computer.line" {
                add(.line([from, to], color ?? Self.pen, width: width(3, 1...64, p), outlined: false), p)
            } else {
                let fill = Drawing.color(style.str("fill"))
                let rect = CGRect(x: from.x, y: from.y, width: to.x - from.x, height: to.y - from.y).standardized
                add(.box(rect, fill: fill, edge: color ?? (fill == nil ? Self.pen : nil), width: width(3, 1...64, p)), p)
            }
            return .succeeded
        }
        // These mark where a drawing begins and ends, and draw nothing. Refusing them makes ChatGPT draw it again.
        if ["bg", "selection", "paste"].contains(tool) || ["on", "off"].contains(c.str("gesture")) { return .succeeded }
        let pen = tool == "pen" || tool.wholeMatch(of: /pen[2-7]/) != nil
        guard pen || tool == "text1" || tool == "eraser" else { return .failed }
        guard let p else { return .skipped }
        guard let raw = c.arr("points"), (1...4096).contains(raw.count) else { return .failed }
        let points = raw.compactMap { point($0, p) }
        guard points.count == raw.count else { return .failed }
        if tool == "eraser" {
            drawing.erase(points, width: width(24, 4...96, p))
        } else if pen {
            add(.line(points, color ?? Self.pen, width: width(4, 1...64, p), outlined: true), p)
        } else {
            let text = c.str("text").trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty || text.count > 8192 { return .failed }
            add(.text(text, at: points[0], color ?? .white, size: width(24, 8...96, p), bubble: true), p)
            reply(text)
        }
        return .succeeded
    }

    private static let pen = Drawing.color("blue")!

    private func add(_ mark: Drawing.Mark, _ p: Pictures.Picture) {
        drawing?.add(mark, on: CGSize(width: device.width, height: device.height), planned: p.captureNs, input: pictures.freshAfter)
    }

    private func scale(_ p: Pictures.Picture) -> CGFloat { CGFloat(device.width) / CGFloat(p.width) }

    /// A picture's point, as [x, y], "x,y" or x and y fields, on the screen.
    private func point(_ value: Any?, _ p: Pictures.Picture) -> CGPoint? {
        let pair: [Double?]
        switch value {
        case let o as JSON: pair = [o.num("x"), o.num("y")]
        case let a as [Any]: pair = a.map { Json.number($0) }
        case let s as String: pair = s.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        default: return nil
        }
        guard pair.count == 2, let x = pair[0], let y = pair[1], x.isFinite, y.isFinite else { return nil }
        return CGPoint(x: CGFloat(toDeviceX(min(max(x, 0), Double(p.width - 1)), p)), y: CGFloat(toDeviceY(min(max(y, 0), Double(p.height - 1)), p)))
    }

    private func fresh(_ p: Pictures.Picture?) -> Bool {
        guard let p else { return false }
        return pictures.isFresh(p)
    }

    /// Taps planned on one picture run one after another, as long as none of them is left out.
    private func tappable(_ p: Pictures.Picture?) -> Bool {
        guard let p else { return false }
        return pictures.isFresh(p) || pictures.inBurst(p)
    }

    /// After a real input, earlier pictures are out of date. Ask for a new one and hold the result back
    /// briefly, so the next picture the server sees after the result already shows the outcome.
    private func settled(
        _ outcome: Outcome, quick: Bool = false, tapOn: Pictures.Picture? = nil, then: @escaping (Status) -> Void
    ) {
        if outcome != .done && outcome != .pasted { return then(status(outcome)) }
        pictures.inputDone(link.nowNs(), tapOn: tapOn)
        if quick { return then(.succeeded) }
        _ = link.after(Self.frameAfterInputMs) { [self] in if !closed { link.wantFrame() } }
        _ = link.after(Self.resultAfterInputMs) { [self] in if !closed { then(.succeeded) } }
    }

    private func toDeviceX(_ x: Double, _ p: Pictures.Picture) -> Float { Float((x + 0.5) * Double(device.width) / Double(p.width)) }
    private func toDeviceY(_ y: Double, _ p: Pictures.Picture) -> Float { Float((y + 0.5) * Double(device.height) / Double(p.height)) }
    private func toPictureX(_ x: Float, _ p: Pictures.Picture) -> Double { Double(x) * Double(p.width) / Double(device.width) - 0.5 }
    private func toPictureY(_ y: Float, _ p: Pictures.Picture) -> Double { Double(y) * Double(p.height) / Double(device.height) - 0.5 }

    /// Picture coordinate from an axis object: exactly one of absolute or relative.
    private func axis(_ value: Any?, _ current: Double?) -> Double? {
        guard let o = value as? JSON else { return Json.number(value) }
        let abs = Json.number(o["absolute"])
        let rel = Json.number(o["relative"])
        if let abs, rel == nil { return abs }
        if let rel, abs == nil, let current { return current + rel }
        return nil
    }

    private func move(_ r: Ready, _ picture: Pictures.Picture?, _ done: @escaping (Status) -> Void) {
        movedSinceTap = true
        let h = held
        guard let p = picture ?? h?.anchor else { return done(.skipped) }
        if h == nil && !tappable(p) { return done(.skipped) }
        let curX = hasPointer ? toPictureX(pointerX, p) : nil
        let curY = hasPointer ? toPictureY(pointerY, p) : nil
        guard let x = axis(r.command["x"], curX), let y = axis(r.command["y"], curY) else { return done(.failed) }
        if x < -0.5 || y < -0.5 || x >= Double(p.width) || y >= Double(p.height) { return done(.failed) }
        let dx = toDeviceX(max(x, 0), p)
        let dy = toDeviceY(max(y, 0), p)
        pointerX = dx
        pointerY = dy
        guard let h else { return done(.succeeded) }
        if abs(h.x - dx) < 0.5 && abs(h.y - dy) < 0.5 { return done(.succeeded) }
        h.x = dx
        h.y = dy
        device.touchMove(dx, dy) { [self] in done(status($0)) }
    }

    /// Clicks normally use the pointer; coordinates on the click itself are taken as a move first.
    private func aimFromCommand(_ c: JSON, _ p: Pictures.Picture?) -> Bool {
        if !c.has("x") && !c.has("y") { return true }
        guard let p, let x = axis(c["x"], nil), let y = axis(c["y"], nil) else { return false }
        if x < 0 || y < 0 || x >= Double(p.width) || y >= Double(p.height) { return false }
        pointerX = toDeviceX(x, p)
        pointerY = toDeviceY(y, p)
        movedSinceTap = true
        return true
    }

    private func click(_ r: Ready, _ picture: Pictures.Picture?, _ done: @escaping (Status) -> Void) {
        let button = r.command.str("button", "left")
        if button != "left" && button != "right" { return done(.failed) }
        if !aimFromCommand(r.command, picture) { return done(.failed) }
        // A long press opens something new, so it needs a current picture and nothing follows it blind.
        let usable = button == "left" ? tappable(picture) : fresh(picture)
        // With no pointer, the move before it was left out. On an out-of-date picture so is this, without stopping what follows.
        if !hasPointer { return done(usable ? .failed : .skipped) }
        let x = pointerX
        let y = pointerY
        let previous = lastTap
        let now = link.nowNs()
        var second = false
        if button == "left", let previous, !previous.paired, !movedSinceTap, previous.stamp == r.stamp,
           previous.x == x, previous.y == y, now - previous.endNs <= Self.doubleTapLimitNs {
            second = true
        }
        if !second && !usable { return done(.skipped) }
        if !device.canControl() { return done(.skipped) }
        let hold = button == "right" ? Self.longPressMs : Self.tapMs
        // The first of two clicks on one picture is a double tap in the making: don't hold it back.
        let pairing = !second && button == "left" &&
            (queue.first.map { $0.command.str("type") == "computer.click" && $0.stamp == r.stamp } ?? false)
        let runEpoch = epoch
        let go = { [self] in
            device.tap(x, y, holdMs: hold) { [self] outcome in
                // An interrupt meanwhile has already reset tap and chain state: don't bring it back.
                if outcome == .done && epoch == runEpoch {
                    let end = link.nowNs()
                    chainStamp = nil
                    if second, let previous {
                        previous.paired = true
                        lastTap = previous
                    } else if button == "left" {
                        lastTap = Tap(stamp: r.stamp ?? -1, x: x, y: y, endNs: end)
                    } else {
                        lastTap = nil
                    }
                    movedSinceTap = false
                }
                settled(outcome, quick: pairing, tapOn: button == "left" && epoch == runEpoch ? picture : nil, then: done)
            }
        }
        let wait = second ? Self.doubleTapGapNs - (now - previous!.endNs) : 0
        if wait <= 0 { return go() }
        _ = link.after(wait / 1_000_000 + 1) { [self] in
            if closed { return }
            if epoch != runEpoch || !device.canControl() { return done(.skipped) }
            go()
        }
    }

    private func doubleClick(_ r: Ready, _ picture: Pictures.Picture?, _ done: @escaping (Status) -> Void) {
        if !aimFromCommand(r.command, picture) { return done(.failed) }
        if !tappable(picture) || !device.canControl() { return done(.skipped) }
        if !hasPointer { return done(.failed) }
        let x = pointerX
        let y = pointerY
        let runEpoch = epoch
        device.tap(x, y, holdMs: Self.tapMs) { [self] first in
            if first != .done { return done(status(first)) }
            // The first tap reached the screen, whatever becomes of the second.
            pictures.inputDone(link.nowNs())
            _ = link.after(Self.doubleTapGapNs / 1_000_000 + 20) { [self] in
                if closed { return }
                // The first tap may have opened a protected screen, or the turn may have moved on.
                if epoch != runEpoch || !device.canControl() { return done(.skipped) }
                device.tap(x, y, holdMs: Self.tapMs) { [self] secondTap in
                    chainStamp = nil
                    lastTap = nil
                    settled(secondTap, tapOn: epoch == runEpoch ? picture : nil, then: done)
                }
            }
        }
    }

    private func press(_ r: Ready, _ picture: Pictures.Picture?, _ done: @escaping (Status) -> Void) {
        if r.command.str("button", "left") != "left" || r.command.has("x") || r.command.has("y") { return done(.failed) }
        guard fresh(picture), let picture, device.canControl() else { return done(.skipped) }
        if !hasPointer { return done(.failed) }
        let x = pointerX
        let y = pointerY
        let runEpoch = epoch
        device.touchDown(x, y) { [self] outcome in
            // Interrupted while pressing: let go rather than leave a stale drag held.
            if outcome == .done && (closed || epoch != runEpoch) {
                device.touchCancel()
                pictures.inputDone(link.nowNs())
                return done(.skipped)
            }
            if outcome == .done {
                let cancel = link.after(Self.holdLimitMs) { [self] in
                    if held != nil { interrupt("held too long") }
                }
                held = Held(anchor: picture, x: x, y: y, cancel: cancel)
            }
            done(status(outcome))
        }
    }

    private func release(_ r: Ready, _ picture: Pictures.Picture?, _ done: @escaping (Status) -> Void) {
        let c = r.command
        let key = c.str("key")
        if !key.isEmpty {
            guard let name = Self.modifierName(key), let i = modifiers.firstIndex(of: name) else { return done(.failed) }
            modifiers.remove(at: i)
            if modifiers.isEmpty {
                modifierBudget?()
                modifierBudget = nil
            }
            return done(.succeeded)
        }
        if c.has("character") || c.has("x") || c.has("y") || c.str("button", "left") != "left" { return done(.failed) }
        if let h = held {
            h.cancel()
            held = nil
            return device.touchUp { [self] outcome in settled(outcome, then: done) }
        }
        if !modifiers.isEmpty {
            modifiers.removeAll()
            modifierBudget?()
            modifierBudget = nil
            return done(.succeeded)
        }
        done(.skipped)
    }

    private func scroll(_ r: Ready, _ picture: Pictures.Picture?, _ done: @escaping (Status) -> Void) {
        let c = r.command
        guard let dxRaw = c.num("dx"), let dyRaw = c.num("dy") else { return done(.failed) }
        if dxRaw == 0 && dyRaw == 0 { return done(.succeeded) }
        guard let p = picture, fresh(p), !scrolled.contains(p.stamp) else { return done(.skipped) }
        if !device.canControl() { return done(.skipped) }
        let w = Float(device.width)
        let h = Float(device.height)
        var vx = Float(dxRaw * Double(w) / Double(p.width))
        var vy = Float(dyRaw * Double(h) / Double(p.height))
        let shrink = max(abs(vx) / (w * 0.9), abs(vy) / (h * 0.8))
        if shrink > 1 {
            vx /= shrink
            vy /= shrink
        }
        func clamp(_ v: Float, _ lo: Float, _ hi: Float) -> Float { min(max(v, lo), hi) }
        let sx = clamp(hasPointer ? pointerX : w / 2, min(w - 2, max(1, 1 - vx)), max(1, min(w - 2, w - 2 - vx)))
        let sy = clamp(hasPointer ? pointerY : h / 2, min(h - 2, max(1, 1 - vy)), max(1, min(h - 2, h - 2 - vy)))
        device.swipe(sx, sy, sx + vx, sy + vy) { [self] outcome in
            if outcome == .done {
                scrolled.insert(p.stamp)
                chainStamp = nil
            }
            settled(outcome, then: done)
        }
    }

    /// Keys and text planned while earlier ones were still going in belong to the same run.
    private func usableForKeys(_ r: Ready, _ picture: Pictures.Picture?) -> Bool {
        if fresh(picture) { return true }
        guard picture != nil, let stamp = r.stamp, let chain = chainStamp else { return false }
        return stamp >= chain
    }

    private func text(_ r: Ready, _ picture: Pictures.Picture?, _ done: @escaping (Status) -> Void) {
        guard let text = r.command["text"] as? String, !text.isEmpty, text.count <= 8192 else { return done(.failed) }
        if !usableForKeys(r, picture) || !device.canControl() { return done(.skipped) }
        let runEpoch = epoch
        device.type(text) { [self] outcome in
            // Keys right after typing (Enter, Tab) still act on the same field, unless the turn moved on.
            chainStamp = outcome == .done && epoch == runEpoch ? r.stamp : nil
            settled(outcome, quick: outcome == .done && continuesChain(r), then: done)
        }
    }

    private func continuesChain(_ r: Ready) -> Bool {
        guard let next = queue.first, let stamp = r.stamp, let nextStamp = next.stamp else { return false }
        let type = next.command.str("type")
        return nextStamp >= stamp && (Self.keyTypes.contains(type) || type == "computer.text")
    }

    private func hold(_ r: Ready, _ picture: Pictures.Picture?, _ done: @escaping (Status) -> Void) {
        guard let name = Self.modifierName(r.command.str("key")) else { return done(.failed) }
        if !usableForKeys(r, picture) { return done(.skipped) }
        if modifiers.contains(name) { return done(.failed) }
        modifiers.append(name)
        if modifierBudget == nil {
            modifierBudget = link.after(Self.holdLimitMs) { [self] in
                modifierBudget = nil
                interrupt("modifier held too long")
            }
        }
        chainStamp = r.stamp
        done(.succeeded)
    }

    private func key(_ r: Ready, _ picture: Pictures.Picture?, _ done: @escaping (Status) -> Void) {
        let c = r.command
        var chord: KeyChord
        if c.str("type") == "computer.hotkey" {
            guard let h = Self.hotkey(c.str("name")) else { return done(.failed) }
            chord = h
        } else {
            guard let raw = (c["key"] as? String) ?? (c["character"] as? String),
                  let parsed = KeyChord.parse([raw]) else { return done(.failed) }
            chord = parsed
            chord.cmd = chord.cmd || modifiers.contains("cmd")
            chord.ctrl = chord.ctrl || modifiers.contains("ctrl")
            chord.alt = chord.alt || modifiers.contains("alt")
            chord.shift = chord.shift || modifiers.contains("shift")
        }
        if !usableForKeys(r, picture) || !device.canControl() { return done(.skipped) }
        let runEpoch = epoch
        let pressed = chord
        device.key(pressed) { [self] outcome in
            let endsChain = pressed.primary && ["c", "x", "v", "z", "y"].contains(pressed.key)
            chainStamp = outcome == .done && !endsChain && epoch == runEpoch ? r.stamp : nil
            settled(outcome, quick: outcome == .done && continuesChain(r), then: done)
        }
    }

    static func hotkey(_ name: String) -> KeyChord? {
        switch name.lowercased() {
        case "select_all": return KeyChord(key: "a", cmd: true)
        case "copy": return KeyChord(key: "c", cmd: true)
        case "cut": return KeyChord(key: "x", cmd: true)
        case "paste": return KeyChord(key: "v", cmd: true)
        case "undo": return KeyChord(key: "z", cmd: true)
        case "redo": return KeyChord(key: "z", cmd: true, shift: true)
        case "back", "browser_back": return KeyChord(key: "back")
        case "home", "home_screen", "launchpad", "show_desktop": return KeyChord(key: "go_home")
        case "recents", "app_switcher", "mission_control", "app_expose": return KeyChord(key: "recents")
        case "spotlight", "search": return KeyChord(key: "spotlight")
        case "notification_center", "control_center", "volume_up", "volume_down": return KeyChord(key: name.lowercased())
        default: return nil
        }
    }

    private func sleep(_ c: JSON, _ done: @escaping (Status) -> Void) {
        let raw: Any? = c["ms"] ?? c["duration_ms"] ?? (c.str("type") == "computer.wait" ? 1000 : nil)
        guard let ms = Json.number(raw), let wait = Json.whole(ms) else { return done(.failed) }
        if wait < 0 || wait >= Self.holdLimitMs { return done(.failed) }
        if held != nil { device.touchPaused(wait) }
        let cancel = link.after(wait) { [self] in
            guard let s = sleeping else { return }
            sleeping = nil
            s.done(.succeeded)
        }
        sleeping = (cancel, done)
    }

    /// What to report for `o`. An input that failed partway also puts earlier pictures out of date.
    private func status(_ o: Outcome) -> Status {
        switch o {
        case .done, .pasted: return .succeeded
        case .refused: return .skipped
        case .invalid: return .failed
        case .partial:
            pictures.inputDone(link.nowNs())
            _ = link.after(Self.frameAfterInputMs) { [self] in if !closed { link.wantFrame() } }
            return .failed
        }
    }

    static func modifierName(_ raw: String) -> String? {
        var n = raw.lowercased().replacingOccurrences(of: "_", with: "")
        for side in ["left", "right"] where n.hasPrefix(side) { n.removeFirst(side.count) }
        for side in ["left", "right"] where n.hasSuffix(side) { n.removeLast(side.count) }
        switch n {
        case "shift": return "shift"
        case "alt", "option", "opt": return "alt"
        case "ctrl", "control": return "ctrl"
        case "cmd", "command", "meta", "super": return "cmd"
        default: return nil
        }
    }
}
