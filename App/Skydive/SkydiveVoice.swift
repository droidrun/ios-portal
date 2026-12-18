import AVFAudio
import Foundation
import MediaPipeTasksAudio
import NaturalLanguage
import os

/// Reads ChatGPT's replies aloud: Phonon on the phone once its model is here, the system voice until then.
/// `speaking` turns true before a run of replies and false after it, so the microphone can rest meanwhile.
@MainActor
final class SkydiveVoice {
    private static let tailMs: UInt64 = 300
    private let logger = Logger(subsystem: "com.mobilerun.skydive", category: "voice")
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

    func say(_ text: String) {
        guard !closed, replies.offer(text, nowNs: uptimeNs()) else { return }
        wake?.resume()
        wake = nil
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
            guard var text = await nextReply() else { break }
            speaking(true)
            while !closed {
                await speak(text)
                if let more = replies.next() {
                    text = more
                    continue
                }
                // A short pause lets the room go quiet before the microphone listens again.
                try? await Task.sleep(nanoseconds: Self.tailMs * 1_000_000)
                guard !closed, let more = replies.next() else { break }
                text = more
            }
            speaking(false)
        }
    }

    private func nextReply() async -> String? {
        while !closed {
            if let text = replies.next() { return text }
            await withCheckedContinuation { wake = $0 }
        }
        return nil
    }

    private func speak(_ text: String) async {
        // Phonon only speaks English; anything else goes to the system voice.
        let english = !text.unicodeScalars.contains { $0.value > 127 && CharacterSet.letters.contains($0) }
        if english {
            phonon.prepare()
            do {
                if try await phonon.speak(text) { return }
            } catch {
                logger.warning("Phonon failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        if !closed { await system.speak(text, english: english) }
    }
}

/// Phonon through MediaPipe, played through its own audio engine.
@MainActor
private final class PhononVoice {
    private let logger = Logger(subsystem: "com.mobilerun.skydive", category: "voice")
    private let player = SpeechPlayer()
    private var tts: TextToSpeech?
    private var loading = false
    private var failed = false
    private var stopped = false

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

    /// Says `text`, or returns false when Phonon isn't ready yet.
    func speak(_ text: String) async throws -> Bool {
        guard let tts, !stopped else { return false }
        let started = uptimeNs()
        var first = true
        for try await chunk in tts.synthesizeStream(text) {
            if stopped || Task.isCancelled { break }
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

    func stop() {
        stopped = true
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
    private var drained: CheckedContinuation<Void, Never>?

    func enqueue(_ samples: [Float], rate: Double) throws {
        let format = try start(rate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        queued += 1
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            onMain { self?.played() }
        }
    }

    /// Waits until everything queued has been heard.
    func drain() async {
        if queued == 0 { return }
        await withCheckedContinuation { drained = $0 }
    }

    func stop() {
        node.stop()
        engine.stop()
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

    private func played() {
        guard queued > 0 else { return }
        queued -= 1
        if queued == 0 {
            drained?.resume()
            drained = nil
        }
    }
}

/// The system voice: the best installed English voice for English, otherwise one for the text's language.
@MainActor
private final class SystemVoice: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var done: CheckedContinuation<Void, Never>?
    private var guardTimer: (() -> Void)?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(_ text: String, english: Bool) async {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Self.voice(for: text, english: english)
        await withCheckedContinuation { c in
            done = c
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
        guardTimer?()
        guardTimer = nil
        done?.resume()
        done = nil
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        onMain { [weak self] in self?.finish() }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        onMain { [weak self] in self?.finish() }
    }

    static func voice(for text: String, english: Bool) -> AVSpeechSynthesisVoice? {
        let language = english ? "en-US" : (NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue ?? "en-US")
        let candidates = AVSpeechSynthesisVoice.speechVoices().filter {
            ($0.language == language || $0.language.hasPrefix(language + "-"))
                && !$0.voiceTraits.contains(.isNoveltyVoice) && !$0.voiceTraits.contains(.isPersonalVoice)
        }
        return candidates.max { $0.quality.rawValue < $1.quality.rawValue } ?? AVSpeechSynthesisVoice(language: language)
    }
}
