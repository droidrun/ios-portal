import AVFAudio
import Foundation
import os
import UIKit

/// Runs Skydive sessions and holds what the card shows: sign-in, runner, phase, microphone.
@MainActor
final class SkydiveController: ObservableObject {
    enum Phase: Equatable {
        case idle
        case connecting
        case live
        case ended(String, accessDenied: Bool)
    }

    enum RunnerState: Equatable {
        case checking
        case ready
        case missing(String)
    }

    static let efforts = ["low", "medium", "high"]
    private static let maxSessionMs: Int64 = 30 * 60 * 1000
    private static let frameEveryMs: Int64 = 125
    /// Well under the shortest Auto-Lock setting, 30 seconds.
    private static let stayAwakeEveryNs: Int64 = 20_000_000_000
    private let logger = Logger(subsystem: "com.mobilerun.skydive", category: "session")

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var signingIn = false
    @Published private(set) var signedIn = false
    @Published private(set) var email: String?
    @Published private(set) var signInError: String?
    @Published private(set) var runner: RunnerState = .checking
    /// The phone is set up to be controlled without the runner.
    @Published private(set) var direct = false
    @Published private(set) var muted = false
    @Published private(set) var label: String?
    @Published var effort: String {
        didSet { UserDefaults.standard.set(effort, forKey: "effort") }
    }
    /// Leaves the microphone on while a reply is read aloud, so the user can interrupt ChatGPT. On unless
    /// the user turned it off.
    @Published var keepListening: Bool {
        didSet {
            UserDefaults.standard.set(keepListening, forKey: "keepListening")
            applyMic()
        }
    }

    /// Shows each reply in the Dynamic Island as well as reading it aloud. On unless the user turned it off.
    @Published var islandReplies: Bool {
        didSet {
            UserDefaults.standard.set(islandReplies, forKey: "islandReplies")
            guard running else { return }
            if islandReplies { island.start() } else { island.end() }
        }
    }

    private let account = ChatGptAccount.shared
    private let island = ReplyIsland()
    private var signInTask: Task<Void, Never>?
    private var connectTask: Task<Void, Never>?
    private var captureTask: Task<Void, Never>?
    private var peer: SkydivePeer?
    private var pictures: Pictures?
    private var session: SkydiveSession?
    private var hands: RunnerHands?
    private var control: ScreenControl?
    private var voice: SkydiveVoice?
    private var speaking = false
    private var micMark: (ns: Int64, energy: Double, speaking: Bool)?
    private var nudge = Nudge()
    private var timers: [() -> Void] = []
    private var wobble: (() -> Void)?

    var running: Bool { phase == .connecting || phase == .live }

    init() {
        let saved = UserDefaults.standard.string(forKey: "effort") ?? "low"
        effort = Self.efforts.contains(saved) ? saved : "low"
        keepListening = UserDefaults.standard.object(forKey: "keepListening") as? Bool ?? true
        islandReplies = UserDefaults.standard.object(forKey: "islandReplies") as? Bool ?? true
        ReplyIsland.endLeftovers()
        RunnerClient.adoptLaunchEnvironment()
        refreshAccount()
        #if !targetEnvironment(simulator)
        Loopback.stopLeftover()
        #endif
        #if DEBUG && !targetEnvironment(simulator)
        DirectSelfCheck.runIfAsked()
        #endif
        Task { await checkRunner() }
    }

    // MARK: - Account

    private func refreshAccount() {
        signedIn = account.signedIn
        email = account.email
    }

    func signIn() {
        guard !signingIn else { return }
        signingIn = true
        signInError = nil
        signInTask = Task {
            do {
                _ = try await account.signIn()
            } catch is CancellationError {
            } catch {
                signInError = error.localizedDescription
            }
            signingIn = false
            refreshAccount()
        }
    }

    func cancelSignIn() {
        account.cancelSignIn()
    }

    func signOut() {
        if running { stop() }
        account.signOut()
        refreshAccount()
    }

    // MARK: - Runner

    func checkRunner() async {
        direct = Control.direct
        if direct {
            runner = .ready
            return
        }
        guard let client = RunnerClient.configured() else {
            runner = .missing("Start the control runner from your Mac")
            return
        }
        do {
            _ = try await client.info()
            runner = .ready
        } catch {
            runner = .missing(error.localizedDescription)
        }
    }

    // MARK: - Session

    func talk() {
        guard !running else { return }
        phase = .connecting
        if islandReplies { island.start() }
        label = nil
        muted = false
        connectTask = Task { await connect() }
    }

    func stop() {
        if let session, !session.closed {
            session.stop()
        } else {
            finish(nil, accessDenied: false)
        }
    }

    func toggleMic() {
        guard running else { return }
        muted.toggle()
        applyMic()
    }

    /// The microphone rests while a reply is read aloud if the user chose to pause it.
    private func applyMic() {
        let on = !muted && !(speaking && !keepListening)
        peer?.setMicOn(on)
        if phase == .live { logger.notice("Mic \(on ? "on" : "off", privacy: .public)\(self.speaking ? " (speaking)" : "", privacy: .public)") }
    }

    private func speakingChanged(_ on: Bool) {
        speaking = on
        applyMic()
        measureMic()
    }

    /// Logs how loud the microphone was during the reply that just ended, or between replies, so it shows
    /// whether echo cancellation keeps ChatGPT from hearing its own voice.
    private func measureMic() {
        guard let peer else { return }
        let now = uptimeNs()
        let wasSpeaking = !speaking
        Task {
            guard let energy = await peer.micEnergy() else { return }
            defer { micMark = (now, energy, !wasSpeaking) }
            guard let mark = micMark, mark.speaking == wasSpeaking, now > mark.ns else { return }
            let seconds = Double(now - mark.ns) / 1e9
            let rms = (max(0, energy - mark.energy) / seconds).squareRoot()
            let db = 20 * log10(max(rms, 1e-5))
            logger.notice("Mic level \(wasSpeaking ? "during a reply" : "between replies", privacy: .public): \(Int(db.rounded()), privacy: .public) dBFS over \(String(format: "%.1f", seconds), privacy: .public) s (\(self.keepListening ? "keep listening" : "paused", privacy: .public), \(self.muted ? "muted" : "unmuted", privacy: .public))")
        }
    }

    private func connect() async {
        do {
            guard await AVAudioApplication.requestRecordPermission() else {
                return finish("Skydive needs the microphone to hear you", accessDenied: false)
            }
            guard let client = Control.pick() else {
                runner = .missing("Start the control runner from your Mac")
                return finish("Start the control runner from your Mac first", accessDenied: false)
            }
            control = client
            let info: RunnerClient.Info
            do {
                info = try await client.info()
                runner = .ready
            } catch {
                runner = .missing(error.localizedDescription)
                throw error
            }
            try Task.checkCancellation()
            var token = try await account.accessToken()
            try Task.checkCancellation()
            let pictures = Pictures()
            self.pictures = pictures
            let peer = SkydivePeer(pictures: pictures, events: self)
            self.peer = peer
            let offer = try await peer.offer()
            try Task.checkCancellation()
            let agent = "MobilerunSkydive/\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") ?? "0") " +
                "(iOS \(UIDevice.current.systemVersion))"
            let answer: Signaling.Answer
            do {
                answer = try await Signaling.open(accessToken: token.access, offerSdp: offer, effort: effort, userAgent: agent)
            } catch let refused as Signaling.Refused where refused.unauthorized {
                token = try await account.accessToken(force: true)
                answer = try await Signaling.open(accessToken: token.access, offerSdp: offer, effort: effort, userAgent: agent)
            }
            try Task.checkCancellation()
            try await peer.answer(answer.sdp)
            try Task.checkCancellation()
            PhononModel.fetch()
            voice = SkydiveVoice { [weak self] on in self?.speakingChanged(on) }
            let hands = RunnerHands(client: client, width: info.width, height: info.height)
            hands.onBanner = { [weak self] in self?.label = $0 }
            hands.onLost = { [weak self] in self?.finish(client.lostMessage, accessDenied: false) }
            self.hands = hands
            let session = SkydiveSession(voice: true, sessionId: answer.sessionId, pictures: pictures, device: hands, link: self)
            self.session = session
            session.start(nil)
            connectTask = nil
        } catch is CancellationError {
            finish(nil, accessDenied: false)
        } catch let refused as Signaling.Refused {
            finish(refused.message, accessDenied: refused.accessDenied)
        } catch {
            logger.error("Couldn't start: \(error.localizedDescription, privacy: .public)")
            finish(error.localizedDescription, accessDenied: false)
        }
    }

    private func finish(_ message: String?, accessDenied: Bool) {
        guard running else { return }
        connectTask?.cancel()
        connectTask = nil
        captureTask?.cancel()
        captureTask = nil
        timers.forEach { $0() }
        timers.removeAll()
        wobble?()
        wobble = nil
        if let session, !session.closed { session.end(message, accessDenied: accessDenied) }
        session = nil
        voice?.close()
        voice = nil
        island.end()
        speaking = false
        micMark = nil
        peer?.close()
        peer = nil
        pictures = nil
        hands = nil
        control?.close()
        control = nil
        nudge.poke()
        phase = message.map { .ended($0, accessDenied: accessDenied) } ?? .idle
        if case .ended(let text, _) = phase { logger.notice("Ended: \(text, privacy: .public)") }
    }

    /// Keeps pictures of the screen coming while the session is live.
    private func capture(_ client: ScreenControl) {
        captureTask = Task {
            var size: (Int, Int)?
            var failures = 0
            var awakeAt = uptimeNs()
            var timed = Int64.min
            while !Task.isCancelled, phase == .live, let peer, let pictures {
                let started = uptimeNs()
                if started - awakeAt > Self.stayAwakeEveryNs {
                    awakeAt = started
                    // Beside the pictures, so one never waits behind a long swipe.
                    Task { try? await client.stayAwake() }
                }
                do {
                    // A picture taken before the last input settled shows a screen that is gone: none is
                    // started that early, and one already on its way is dropped unread.
                    let settles = pictures.freshAfter
                    if settles > started { try await Task.sleep(nanoseconds: UInt64(settles - started)) }
                    let frame = try await client.frame(wanted: pictures.isCurrent)
                    if Task.isCancelled || phase != .live { break }
                    failures = 0
                    guard let frame else { continue }
                    if let size, size != (frame.width, frame.height) {
                        if let info = try? await client.info() { hands?.resize(width: info.width, height: info.height) }
                        session?.windowChanged()
                    }
                    size = (frame.width, frame.height)
                    peer.push(frame)
                    let input = pictures.freshAfter
                    if input != timed, input > 0, frame.captureNs >= input {
                        timed = input
                        logger.debug("Picture \((uptimeNs() - input) / 1_000_000) ms after the last input settled")
                    }
                } catch is CancellationError {
                    break
                } catch {
                    failures += 1
                    if failures >= 3 { return finish(client.lostMessage, accessDenied: false) }
                }
                await nudge.wait(ms: Self.frameEveryMs - (uptimeNs() - started) / 1_000_000)
            }
        }
    }
}

extension SkydiveController: SkydiveLink {
    func send(_ message: JSON) -> Bool {
        let ok = peer?.send(Json.string(message)) ?? false
        if !ok && running { onMain { [weak self] in self?.finish("Lost the connection to ChatGPT", accessDenied: false) } }
        return ok
    }

    func activated() {
        guard let hands, let client = control else { return }
        logger.notice("Session live")
        phase = .live
        applyMic()
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType.rawValue).joined(separator: ",")
        logger.notice("Audio out: \(outputs, privacy: .public)")
        // ChatGPT starts from the home screen rather than this app.
        hands.key(KeyChord(key: "go_home")) { _ in }
        capture(client)
        timers.append(onMain(after: Self.maxSessionMs) { [weak self] in
            self?.finish("Skydive stopped after 30 minutes", accessDenied: false)
        })
    }

    func ended(_ message: String?, accessDenied: Bool) {
        onMain { [weak self] in self?.finish(message, accessDenied: accessDenied) }
    }

    func nowNs() -> Int64 { uptimeNs() }

    func after(_ ms: Int64, _ block: @escaping () -> Void) -> () -> Void {
        onMain(after: ms) { block() }
    }

    func wantFrame() { nudge.poke() }

    func reply(_ text: String) {
        if voice?.say(text) == true { island.show(text) }
    }

    func answering(typed: Bool) {
        // With the microphone paused the user can't speak over a reply, so a quiet spell means nothing.
        let cut = typed || keepListening
        logger.notice("New answer (\(typed ? "typed" : "after a quiet spell", privacy: .public))\(cut ? "" : ", reply kept", privacy: .public)")
        if cut { voice?.hush() }
    }

    /// Kept in the phone's log, to tell afterwards what ChatGPT asked for. The session leaves out anything typed.
    func log(_ line: String) { logger.notice("\(line, privacy: .public)") }
}

extension SkydiveController: SkydivePeerEvents {
    func peerMessage(_ text: String) { session?.onMessage(text) }

    func peerLost(_ reason: String) {
        logger.warning("\(reason, privacy: .public)")
        finish("Lost the connection to ChatGPT", accessDenied: false)
    }

    func peerWobble(down: Bool) {
        wobble?()
        wobble = nil
        if down {
            wobble = onMain(after: 8_000) { [weak self] in self?.finish("Lost the connection to ChatGPT", accessDenied: false) }
        }
    }
}

/// Wakes the capture loop early when the session wants a new picture.
@MainActor
final class Nudge {
    private var waiter: CheckedContinuation<Void, Never>?
    private var generation = 0
    private var owed = false

    func wait(ms: Int64) async {
        if owed || ms <= 0 {
            owed = false
            return
        }
        generation += 1
        let mine = generation
        await withCheckedContinuation { c in
            waiter = c
            onMain(after: ms) { [weak self] in
                if self?.generation == mine { self?.wake() }
            }
        }
    }

    func poke() {
        if waiter != nil { wake() } else { owed = true }
    }

    private func wake() {
        let w = waiter
        waiter = nil
        w?.resume()
    }
}
