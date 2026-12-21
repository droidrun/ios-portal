import AVFAudio
import Foundation
import MediaPipeTasksAudio
import os

/// Reads ChatGPT's replies aloud: English with Phonon once its model is here, the rest (and English until
/// then) with the system voice in the reply's language.
/// `speaking` turns true before a run of replies and false after it, so the microphone can rest meanwhile.
@MainActor
final class SkydiveVoice {
    private static let tailMs: UInt64 = 300
    private let logger = Logger(subsystem: "com.mobilerun.autopilot", category: "voice")
    private let replies = SpokenReplies()
    private let speaking: (Bool) -> Void
    private let phonon = PhononVoice()
    private let system = SystemVoice()
    private var loop: Task<Void, Never>?
    private var wake: CheckedContinuation<Void, Never>?
    private var closed = false

    init(speaking: @escaping (Bool) -> Void) {
        self.speaking = speaking
        phonon.prepare()
        loop = Task { await run() }
    }

    /// Whether the reply will be said: one that was just said is not said again.
    @discardableResult
    func say(_ text: String) -> Bool {
        guard !closed, replies.offer(text, nowNs: uptimeNs()) else { return false }
        wake?.resume()
        wake = nil
        return true
    }

    /// ChatGPT moved on to a new request: stop the reply being read and drop the ones waiting.
    func hush() {
        if closed { return }
        replies.clear()
        phonon.interrupt()
        system.stop()
    }

    /// Stops talking at once.
    func close() {
        closed = true
        replies.clear()
        loop?.cancel()
        wake?.resume()
        wake = nil
        phonon.stop()
        system.stop()
    }

    private func run() async {
        while !closed {
            guard var reply = await nextReply() else { break }
            speaking(true)
            while !closed {
                await speak(reply)
                if let more = replies.next() {
                    reply = more
                    continue
                }
                // A short pause lets the room go quiet before the microphone listens again.
                try? await Task.sleep(nanoseconds: Self.tailMs * 1_000_000)
                guard !closed, let more = replies.next() else { break }
                reply = more
            }
            speaking(false)
        }
    }

    private func nextReply() async -> SpokenReplies.Reply? {
        while !closed {
            if let reply = replies.next() { return reply }
            await withCheckedContinuation { wake = $0 }
        }
        return nil
    }

    private func speak(_ reply: SpokenReplies.Reply) async {
        let text = reply.text
        let reading = ReplyLanguage.reading(text)
        let language = reading.language
        let started = uptimeNs()
        var engine = "the system voice"
        defer {
            let ms = (uptimeNs() - started) / 1_000_000
            if !closed && !live(reply) {
                logger.notice("Stopped: ChatGPT moved on (\(engine, privacy: .public), after \(ms) ms)")
            } else if !closed {
                logger.notice("Said \(text.count) characters (\(language ?? "default", privacy: .public)) with \(engine, privacy: .public) in \(ms) ms")
            }
        }
        // A hush may land after the reply left the queue but before it is said.
        guard live(reply) else { return }
        if let words = reading.phonon {
            phonon.prepare()
            do {
                engine = "Phonon"
                if try await phonon.speak(words) { return }
                engine = "the system voice"
            } catch {
                engine = "the system voice"
                if live(reply) { logger.warning("Phonon failed: \(error.localizedDescription, privacy: .public)") }
            }
        }
        // Words cut off by a new answer aren't picked up by the other voice.
        if live(reply) { await system.speak(text, language: language) }
    }

    private func live(_ reply: SpokenReplies.Reply) -> Bool { !closed && reply.generation == replies.generation }
}

/// Phonon through MediaPipe, played through its own audio engine.
@MainActor
private final class PhononVoice {
    private let logger = Logger(subsystem: "com.mobilerun.autopilot", category: "voice")
    private let player = SpeechPlayer()
    private var tts: TextToSpeech?
    private var loading = false
    private var failed = false
    private var stopped = false
    private var generation = 0

    func prepare() {
        guard tts == nil, !loading, !failed, !stopped, PhononModel.ready else { return }
        loading = true
        let started = uptimeNs()
        let model = PhononModel.file.path
        let cache = FileManager.default.temporaryDirectory.appending(path: "phonon").path
        Task.detached(priority: .userInitiated) {
            let result = Result { () throws -> TextToSpeech in
                try FileManager.default.createDirectory(atPath: cache, withIntermediateDirectories: true)
                let options = TextToSpeechOptions(
                    baseOptions: TTSBaseOptions(modelAssetPath: model, delegate: .cpu),
                    defaultVoiceId: PhononModel.voice,
                    cacheDirectory: cache
                )
                return try TextToSpeech(options: options)
            }
            await MainActor.run { self.loadedResult(result, started: started) }
        }
    }

    private func loadedResult(_ result: Result<TextToSpeech, Error>, started: Int64) {
        loading = false
        switch result {
        case .success(let loaded):
            tts = loaded
            logger.notice("Phonon loaded in \((uptimeNs() - started) / 1_000_000) ms")
        case .failure(let error):
            failed = true
            logger.warning("Phonon unavailable: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Says `text`, or returns false when Phonon isn't ready yet. An interrupted reply counts as said.
    func speak(_ text: String) async throws -> Bool {
        guard let tts, !stopped else { return false }
        let turn = generation
        let started = uptimeNs()
        var first = true
        for try await chunk in tts.synthesizeStream(text) {
            if stopped || generation != turn || Task.isCancelled { break }
            if chunk.samples.isEmpty { continue }
            try player.enqueue(chunk.samples, rate: Double(chunk.sampleRateHz))
            if first {
                first = false
                logger.debug("First audio after \((uptimeNs() - started) / 1_000_000) ms")
            }
        }
        await player.drain()
        return true
    }

    /// Drops what is being said; the next reply speaks normally.
    func interrupt() {
        generation += 1
        player.flush()
    }

    func stop() {
        stopped = true
        generation += 1
        tts?.cancel()
        player.stop()
    }
}

/// Plays mono float speech as it arrives.
@MainActor
private final class SpeechPlayer {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private var format: AVAudioFormat?
    private var queued = 0
    private var epoch = 0
    private var drained: CheckedContinuation<Void, Never>?

    func enqueue(_ samples: [Float], rate: Double) throws {
        let format = try start(rate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        queued += 1
        let mine = epoch
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            onMain { self?.played(mine) }
        }
    }

    /// Waits until everything queued has been heard.
    func drain() async {
        if queued == 0 { return }
        await withCheckedContinuation { drained = $0 }
    }

    /// Drops everything queued at once and stays ready for more.
    func flush() {
        guard engine.isRunning else { return }
        reset()
        node.play()
    }

    func stop() {
        reset()
        engine.stop()
    }

    private func reset() {
        epoch += 1
        if format != nil { node.stop() }
        queued = 0
        drained?.resume()
        drained = nil
    }

    private func start(_ rate: Double) throws -> AVAudioFormat {
        if let format, format.sampleRate == rate, engine.isRunning { return format }
        if format == nil {
            engine.attach(node)
        } else {
            engine.disconnectNodeOutput(node)
        }
        guard let wanted = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else {
            throw CocoaError(.featureUnsupported)
        }
        engine.connect(node, to: engine.mainMixerNode, format: wanted)
        try engine.start()
        node.play()
        format = wanted
        return wanted
    }

    private func played(_ from: Int) {
        guard from == epoch, queued > 0 else { return }
        queued -= 1
        if queued == 0 {
            drained?.resume()
            drained = nil
        }
    }
}

/// The system voice: the best installed voice for the reply's language, or the default voice without one.
@MainActor
private final class SystemVoice: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var done: CheckedContinuation<Void, Never>?
    private var current: ObjectIdentifier?
    private var guardTimer: (() -> Void)?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(_ text: String, language: String?) async {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = language.flatMap(Self.voice(for:))
        await withCheckedContinuation { c in
            done = c
            current = ObjectIdentifier(utterance)
            // Speech runs near 15 characters a second; this only guards against a lost callback.
            guardTimer = onMain(after: 5_000 + Int64(text.count) * 150) { [weak self] in self?.finish() }
            synthesizer.speak(utterance)
        }
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        finish()
    }

    private func finish() {
        current = nil
        guardTimer?()
        guardTimer = nil
        done?.resume()
        done = nil
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        ended(ObjectIdentifier(u))
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        ended(ObjectIdentifier(u))
    }

    /// A late callback for a cut-off utterance must not end the next one.
    private nonisolated func ended(_ id: ObjectIdentifier) {
        onMain { [weak self] in
            if self?.current == id { self?.finish() }
        }
    }

    static func voice(for language: String) -> AVSpeechSynthesisVoice? {
        let tag = ReplyLanguage.voiceTag(language)
        let candidates = AVSpeechSynthesisVoice.speechVoices().filter {
            ($0.language == tag || $0.language.hasPrefix(tag + "-"))
                && !$0.voiceTraits.contains(.isNoveltyVoice) && !$0.voiceTraits.contains(.isPersonalVoice)
        }
        return candidates.max { $0.quality.rawValue < $1.quality.rawValue } ?? AVSpeechSynthesisVoice(language: tag)
    }
}
