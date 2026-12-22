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
    /// How often a still screen is sent again.
    private static let stillEveryNs: Int64 = 450_000_000
    private static let sharingWaitMs: Int64 = 60_000
    /// How long Cellular Data gets to come back once control has connected without it.
    private static let backOnline: Duration = .seconds(30)
    /// The Start Sharing sheet takes a Home press for itself and is closed this long after it.
    private static let sheetCloseMs: Int64 = 1500
    /// Well under the shortest Auto-Lock setting, 30 seconds.
    private static let stayAwakeEveryNs: Int64 = 20_000_000_000
    private let logger = Logger(subsystem: "com.mobilerun.autopilot", category: "session")

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var signingIn = false
    @Published private(set) var signedIn = false
    @Published private(set) var email: String?
    @Published private(set) var signInError: String?
    @Published private(set) var runner: RunnerState = .checking
    /// The phone is set up to be controlled through its own services.
    @Published private(set) var direct = false
    @Published private(set) var muted = false
    @Published private(set) var label: String?
    /// A session is waiting for the user to start sharing the screen.
    @Published private(set) var needsSharing = false
    /// What a session that is connecting waits for, when it is more than the connection.
    @Published private(set) var step: String?
    /// Starting on cellular needs the shortcut, and the user is shown how to add it.
    @Published private(set) var needsShortcut = false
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

    /// Reads each reply aloud. On unless the user turned it off: replies are then only shown.
    @Published var speakReplies: Bool {
        didSet {
            UserDefaults.standard.set(speakReplies, forKey: "speakReplies")
            if !speakReplies { voice?.hush() } else if phase == .live, voice == nil { startVoice() }
        }
    }

    /// Shows each reply in the Dynamic Island. On unless the user turned it off.
    @Published var islandReplies: Bool {
        didSet {
            UserDefaults.standard.set(islandReplies, forKey: "islandReplies")
            guard running else { return }
            if islandReplies { island.start() } else { island.end() }
        }
    }

    private let account = ChatGptAccount.shared
    private let island = ReplyIsland()
    /// Replies shown without being read aloud: like spoken ones, the same reply isn't repeated.
    private let shown = SpokenReplies()
    private var signInTask: Task<Void, Never>?
    private var connectTask: Task<Void, Never>?
    /// Goes up with every attempt to connect and every end, so an attempt that was stopped can tell.
    private var attempt = 0
    /// The latest attempt. The next one starts once it has let go of what it took.
    private var lastConnect: Task<Void, Never>?
    private var captureTask: Task<Void, Never>?
    private var videoTask: Task<Void, Never>?
    private let feed = ScreenFeed()
    /// ChatGPT sees the screen as video the user shares, not as pictures a runner takes.
    private var video = false
    private var atHome = false
    /// The picture last sent on, and when it went.
    private var sent: (width: Int, height: Int, captureNs: Int64, atNs: Int64)?
    private var peer: SkydivePeer?
    private var pictures: Pictures?
    private var session: SkydiveSession?
    private var hands: RunnerHands?
    private var control: ScreenControl?
    private var voice: SkydiveVoice?
    private var speaking = false
    private var nudge = Nudge()
    private var timers: [() -> Void] = []
    private var wobble: (() -> Void)?

    var running: Bool { phase == .connecting || phase == .live }

    init() {
        let saved = UserDefaults.standard.string(forKey: "effort") ?? "low"
        effort = Self.efforts.contains(saved) ? saved : "low"
        keepListening = UserDefaults.standard.object(forKey: "keepListening") as? Bool ?? true
        speakReplies = UserDefaults.standard.object(forKey: "speakReplies") as? Bool ?? true
        islandReplies = UserDefaults.standard.object(forKey: "islandReplies") as? Bool ?? true
        ReplyIsland.endLeftovers()
        RunnerClient.adoptLaunchEnvironment()
        refreshAccount()
        #if !targetEnvironment(simulator)
        // A run of the app that was killed may have left its tunnel up.
        Loopback.stop()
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
        guard let client = Control.pick() as? RunnerClient else {
            runner = .missing(Control.setUp)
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
        attempt += 1
        let (mine, before) = (attempt, lastConnect)
        let task = Task {
            var cellular = false
            if Control.direct {
                cellular = await PhoneNetwork.onlyCellular()
                // On cellular the app is left for a shortcut first, and the sheet would be in its way.
                if !cellular && mine == attempt { share() }
            }
            await before?.value
            await connect(mine, cellular: cellular)
        }
        connectTask = task
        lastConnect = task
    }

    /// Asks the user to share the screen: in direct control it goes to ChatGPT as video, which iOS only gives
    /// an app that way. False when that ended the session.
    @discardableResult
    private func share() -> Bool {
        guard feed.start({ [weak self] on in onMain { self?.sharingChanged(on) } }) else {
            finish("This build can't receive the screen", accessDenied: false)
            return false
        }
        video = true
        needsSharing = true
        ScreenBroadcast.ask()
        timers.append(onMain(after: Self.sharingWaitMs) { [weak self] in
            guard let self, self.needsSharing else { return }
            self.finish("Start sharing the screen so ChatGPT can see it", accessDenied: false)
        })
        return true
    }

    /// Shows the Start Sharing sheet again, for a user who closed it.
    func askForSharing() {
        if needsSharing { ScreenBroadcast.ask() }
    }

    private func sharingChanged(_ on: Bool) {
        guard running, video else { return }
        logger.notice("Screen sharing \(on ? "started" : "stopped", privacy: .public)")
        needsSharing = !on
        if !on { return finish("Screen sharing stopped", accessDenied: false) }
        if phase == .live { goHome() }
    }

    /// ChatGPT starts from the home screen rather than this app.
    private func goHome() {
        guard !atHome, let session else { return }
        atHome = true
        session.goHome()
        // A sheet that took that press left this app in front.
        timers.append(onMain(after: Self.sheetCloseMs) { [weak self] in
            guard let self, phase == .live, UIApplication.shared.applicationState != .background else { return }
            self.session?.goHome()
        })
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
    }

    /// Throws once this attempt was stopped, before it touches the session started after it.
    private func still(_ mine: Int) throws {
        if mine != attempt || Task.isCancelled { throw CancellationError() }
    }

    private func connect(_ mine: Int, cellular: Bool) async {
        do {
            try still(mine)
            if cellular && !needsShortcut && !CellularStart.shared.known {
                needsShortcut = true
                return finish("On cellular, starting takes a shortcut", accessDenied: false)
            }
            let allowed = await AVAudioApplication.requestRecordPermission()
            try still(mine)
            guard allowed else { return finish("Skydive needs the microphone to hear you", accessDenied: false) }
            guard let client = Control.pick() else {
                runner = .missing(Control.setUp)
                return finish(Control.setUp, accessDenied: false)
            }
            control = client
            let info: RunnerClient.Info
            do {
                info = cellular ? try await connectOffCellular(client, mine) : try await client.info()
            } catch let missing as CellularStart.NotRun {
                if mine == attempt { needsShortcut = true }
                throw missing
            } catch {
                // On cellular a failure says nothing about the pairing, and the user can try again at once.
                if mine == attempt && !cellular { runner = .missing(error.localizedDescription) }
                throw error
            }
            try still(mine)
            runner = .ready
            needsShortcut = false
            if cellular {
                guard share() else { return }
                step = "Waiting for Cellular Data to come back on…"
                let back = await PhoneNetwork.wait(for: [.cellular, .wifi], up: true, limit: Self.backOnline)
                try still(mine)
                guard back else { return finish("Cellular Data is still off. Turn it on in Control Center and try again.", accessDenied: false) }
                step = nil
            }
            var token = try await account.accessToken()
            try still(mine)
            let pictures = Pictures()
            self.pictures = pictures
            let peer = SkydivePeer(pictures: pictures, events: self)
            self.peer = peer
            let offer = try await peer.offer()
            try still(mine)
            let agent = "MobilerunSkydive/\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") ?? "0") " +
                "(iOS \(UIDevice.current.systemVersion))"
            let answer: Signaling.Answer
            do {
                answer = try await Signaling.open(accessToken: token.access, offerSdp: offer, effort: effort, userAgent: agent)
            } catch let refused as Signaling.Refused where refused.unauthorized {
                token = try await account.accessToken(force: true)
                answer = try await Signaling.open(accessToken: token.access, offerSdp: offer, effort: effort, userAgent: agent)
            }
            try still(mine)
            try await peer.answer(answer.sdp)
            try still(mine)
            if speakReplies { startVoice() }
            let hands = RunnerHands(client: client, width: info.width, height: info.height)
            hands.onBanner = { [weak self] in self?.label = $0.isEmpty ? nil : $0 }
            // A request still out when the session ended may fail later: that isn't the next session's loss.
            hands.onLost = { [weak self] in
                guard let self, mine == self.attempt else { return }
                self.finish(client.lostMessage, accessDenied: false)
            }
            self.hands = hands
            let session = SkydiveSession(voice: true, sessionId: answer.sessionId, pictures: pictures, device: hands, link: self)
            self.session = session
            session.start(nil)
            connectTask = nil
        } catch {
            // The stop that ended this attempt cleaned up after it.
            guard mine == attempt else { return }
            if error is CancellationError { return finish(nil, accessDenied: false) }
            if let refused = error as? Signaling.Refused { return finish(refused.message, accessDenied: refused.accessDenied) }
            logger.error("Couldn't start: \(error.localizedDescription, privacy: .public)")
            finish(error.localizedDescription, accessDenied: false)
        }
    }

    /// Connects while the user's shortcut keeps Cellular Data off.
    private func connectOffCellular(_ client: ScreenControl, _ mine: Int) async throws -> RunnerClient.Info {
        // What iOS asks the user the first time comes up before the app is left for Shortcuts.
        try await client.prepareOffline()
        try still(mine)
        logger.notice("On cellular: running the shortcut")
        step = "Turning Cellular Data off for a moment…"
        return try await CellularStart.shared.run {
            try still(mine)
            let off = await PhoneNetwork.wait(for: [.cellular], up: false, limit: .seconds(5))
            logger.notice("Cellular Data \(off ? "off" : "still on", privacy: .public): connecting")
            defer { if mine == attempt { step = nil } }
            return try await client.info()
        }
    }

    private func finish(_ message: String?, accessDenied: Bool) {
        guard running else { return }
        attempt += 1
        connectTask?.cancel()
        connectTask = nil
        captureTask?.cancel()
        captureTask = nil
        videoTask?.cancel()
        videoTask = nil
        feed.stop()
        video = false
        needsSharing = false
        step = nil
        atHome = false
        sent = nil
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
            var failures = 0
            var awakeAt = uptimeNs()
            while !Task.isCancelled, phase == .live, let pictures {
                let started = uptimeNs()
                if started - awakeAt > Self.stayAwakeEveryNs {
                    awakeAt = started
                    // Beside the pictures, so one never waits behind a long swipe.
                    Task { try? await client.stayAwake() }
                }
                var wait = Self.frameEveryMs
                do {
                    if let camera = client as? ScreenCamera {
                        // A picture taken before the last input settled shows a screen that is gone: none is
                        // started that early, and one already on its way is dropped.
                        let settles = pictures.freshAfter
                        if settles > started { try await Task.sleep(nanoseconds: UInt64(settles - started)) }
                        let frame = try await camera.frame()
                        if Task.isCancelled || phase != .live { break }
                        failures = 0
                        guard pictures.isCurrent(frame.captureNs) else { continue }
                        await show(frame, from: client)
                    } else {
                        // Video sends nothing while the screen is still, so the last frame goes again as
                        // the screen now: when ChatGPT is owed a picture from after an input, and now and then.
                        let owed = !pictures.hasFresh()
                        let due = owed ? pictures.freshAfter + ScreenFeed.lagNs : (sent?.atNs ?? 0) + Self.stillEveryNs
                        if started < due {
                            if owed { wait = max(1, (due - started) / 1_000_000 + 1) }
                        } else if let frame = feed.still(nowNs: started) {
                            await show(frame, from: client)
                        } else if owed {
                            wait = 20
                        }
                    }
                } catch is CancellationError {
                    break
                } catch {
                    failures += 1
                    if failures >= 3 { return finish(client.lostMessage, accessDenied: false) }
                }
                await nudge.wait(ms: wait - (uptimeNs() - started) / 1_000_000)
            }
        }
    }

    /// Sends a picture on to ChatGPT, unless a later one already went.
    private func show(_ frame: RunnerClient.Frame, from client: ScreenControl) async {
        guard phase == .live, frame.captureNs > sent?.captureNs ?? .min else { return }
        if let sent, (sent.width, sent.height) != (frame.width, frame.height) {
            if let info = try? await client.info() { hands?.resize(width: info.width, height: info.height) }
            session?.windowChanged()
            guard phase == .live, frame.captureNs > self.sent?.captureNs ?? .min else { return }
        }
        guard let peer, let pictures else { return }
        sent = (frame.width, frame.height, frame.captureNs, uptimeNs())
        peer.push(frame)
    }
}

extension SkydiveController: SkydiveLink {
    func send(_ message: JSON) -> Bool {
        let ok = peer?.send(Json.string(message)) ?? false
        if !ok && running { onMain { [weak self] in self?.finish("Lost the connection to ChatGPT", accessDenied: false) } }
        return ok
    }

    func activated() {
        guard hands != nil, let client = control else { return }
        logger.notice("Session live")
        phase = .live
        applyMic()
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType.rawValue).joined(separator: ",")
        logger.notice("Audio out: \(outputs, privacy: .public)")
        // Going home takes the Start Sharing sheet away, so with video it waits for the sharing to start.
        if !video || feed.connected { goHome() }
        if video {
            videoTask = Task { [feed] in
                for await frame in feed.frames() { await show(frame, from: client) }
            }
        }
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
        guard speakReplies else {
            if shown.offer(text, nowNs: uptimeNs()) {
                shown.clear()
                island.show(text)
            }
            return
        }
        if voice?.say(text) == true { island.show(text) }
    }

    private func startVoice() {
        PhononModel.fetch()
        voice = SkydiveVoice { [weak self] on in self?.speakingChanged(on) }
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
