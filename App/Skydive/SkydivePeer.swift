import AVFAudio
import CoreVideo
import Foundation
import WebRTC

@MainActor
protocol SkydivePeerEvents: AnyObject {
    func peerMessage(_ text: String)
    func peerLost(_ reason: String)
    func peerWobble(down: Bool)
}

/// The WebRTC side of a session: screen video (H.264, every picture stamped), the microphone and the
/// data channel. Call from the main thread; events arrive on the main thread.
final class SkydivePeer: NSObject {
    enum SetupError: LocalizedError {
        case failed(String)
        var errorDescription: String? { if case .failed(let why) = self { return why }; return nil }
    }

    private let pictures: Pictures
    private weak var events: SkydivePeerEvents?
    private let factory: RTCPeerConnectionFactory
    private let recent = RecentCaptures()
    private let stamps = CaptureStamp(wallClockMs: Int64(Date().timeIntervalSince1970 * 1000), originNs: uptimeNs())
    private var pc: RTCPeerConnection?
    private var channel: RTCDataChannel?
    private var source: RTCVideoSource?
    private var capturer: RTCVideoCapturer?
    private var mic: RTCAudioTrack?
    private var videoSender: RTCRtpSender?
    private var pool: CVPixelBufferPool?
    private var poolSize = (0, 0)
    private let closedFlag = Flag()

    init(pictures: Pictures, events: SkydivePeerEvents) {
        self.pictures = pictures
        self.events = events
        Self.configureAudio()
        let encoders = StampingEncoderFactory()
        factory = RTCPeerConnectionFactory(encoderFactory: encoders, decoderFactory: RTCDefaultVideoDecoderFactory())
        super.init()
        encoders.stamp = { [weak self] image in self?.stamp(image) }
    }

    /// Voice chat on the speaker, so ChatGPT is heard without holding the phone to the ear.
    private static func configureAudio() {
        let config = RTCAudioSessionConfiguration.webRTC()
        config.category = AVAudioSession.Category.playAndRecord.rawValue
        config.mode = AVAudioSession.Mode.voiceChat.rawValue
        config.categoryOptions = [.defaultToSpeaker, .allowBluetoothHFP]
        RTCAudioSessionConfiguration.setWebRTC(config)
    }

    /// Builds the connection and returns the complete offer, ICE candidates included.
    func offer() async throws -> String {
        let config = RTCConfiguration()
        config.iceServers = []
        config.sdpSemantics = .unifiedPlan
        config.bundlePolicy = .maxBundle
        config.tcpCandidatePolicy = .disabled
        config.continualGatheringPolicy = .gatherOnce
        let none = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let connection = factory.peerConnection(with: config, constraints: none, delegate: self) else {
            throw SetupError.failed("Couldn't create the connection")
        }
        pc = connection

        let mic = factory.audioTrack(with: factory.audioSource(with: none), trackId: "mic")
        mic.isEnabled = false
        self.mic = mic
        let audio = RTCRtpTransceiverInit()
        audio.direction = .sendRecv
        audio.streamIds = ["skydive"]
        connection.addTransceiver(with: mic, init: audio)

        let source = factory.videoSource(forScreenCast: true)
        self.source = source
        capturer = RTCVideoCapturer(delegate: source)
        let video = RTCRtpTransceiverInit()
        video.direction = .sendOnly
        video.streamIds = ["skydive"]
        videoSender = connection.addTransceiver(with: factory.videoTrack(with: source, trackId: "screen"), init: video)?.sender
        tuneVideoSender()

        let channelConfig = RTCDataChannelConfiguration()
        channelConfig.isNegotiated = true
        channelConfig.channelId = 0
        channelConfig.isOrdered = true
        channel = connection.dataChannel(forLabel: "", configuration: channelConfig)
        channel?.delegate = self

        let offer: RTCSessionDescription = try await withCheckedThrowingContinuation { c in
            connection.offer(for: none) { sdp, error in
                if let sdp { c.resume(returning: sdp) } else { c.resume(throwing: SetupError.failed("Couldn't create offer")) }
            }
        }
        if !offer.sdp.contains("H264/") { throw SetupError.failed("This device can't encode H.264 video") }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            connection.setLocalDescription(offer) { error in
                if error == nil { c.resume() } else { c.resume(throwing: SetupError.failed("Couldn't set offer")) }
            }
        }
        // Everything goes in one offer: wait briefly for local candidates.
        for _ in 0..<100 where connection.iceGatheringState != .complete {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard let sdp = connection.localDescription?.sdp else { throw SetupError.failed("No local description") }
        return sdp
    }

    func answer(_ sdp: String) async throws {
        guard let connection = pc else { throw SetupError.failed("Closed") }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            connection.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: sdp)) { error in
                if error == nil { c.resume() } else { c.resume(throwing: SetupError.failed("Couldn't set answer")) }
            }
        }
        tuneVideoSender()
    }

    private func tuneVideoSender() {
        guard let sender = videoSender else { return }
        let params = sender.parameters
        params.degradationPreference = NSNumber(value: RTCDegradationPreference.maintainResolution.rawValue)
        params.encodings.forEach { $0.maxBitrateBps = 1_500_000 }
        sender.parameters = params
    }

    func send(_ text: String) -> Bool {
        guard let channel, !closedFlag.value, channel.readyState == .open else { return false }
        return channel.sendData(RTCDataBuffer(data: Data(text.utf8), isBinary: false))
    }

    func setMicOn(_ on: Bool) {
        mic?.isEnabled = on
    }

    /// Sends one picture of the screen, captured at `frame.captureNs`.
    func push(_ frame: RunnerClient.Frame) {
        guard let source, let capturer, !closedFlag.value, let buffer = pixelBuffer(frame) else { return }
        recent.add(frame.captureNs)
        let video = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: buffer), rotation: ._0, timeStampNs: frame.captureNs)
        source.capturer(capturer, didCapture: video)
    }

    private func pixelBuffer(_ frame: RunnerClient.Frame) -> CVPixelBuffer? {
        if pool == nil || poolSize != (frame.width, frame.height) {
            let attrs: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey: frame.width,
                kCVPixelBufferHeightKey: frame.height,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            ]
            pool = nil
            CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool)
            poolSize = (frame.width, frame.height)
        }
        guard let pool else { return nil }
        var out: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out) == kCVReturnSuccess, let buffer = out else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        let copy = min(rowBytes, frame.width * 4)
        frame.pixels.withUnsafeBytes { src in
            for row in 0..<frame.height {
                memcpy(base + row * rowBytes, src.baseAddress! + row * frame.stride, copy)
            }
        }
        return buffer
    }

    /// The microphone's total audio energy so far, as WebRTC measures what it captures.
    func micEnergy() async -> Double? {
        guard let pc else { return nil }
        return await withCheckedContinuation { c in
            pc.statistics { report in
                let source = report.statistics.values.first {
                    $0.type == "media-source" && ($0.values["kind"] as? String) == "audio"
                }
                c.resume(returning: (source?.values["totalAudioEnergy"] as? NSNumber)?.doubleValue)
            }
        }
    }

    func close() {
        if closedFlag.value { return }
        closedFlag.value = true
        channel?.delegate = nil
        channel?.close()
        pc?.close()
        pc = nil
        channel = nil
        source = nil
        capturer = nil
        mic = nil
    }

    /// Runs on the encoder's thread: names the picture and puts its stamp in the bitstream.
    private func stamp(_ image: RTCEncodedImage) {
        let captureNs = recent.nearest(to: image.captureTimeMs * 1_000_000)
        let stamp = stamps.next(captureNs)
        pictures.add(stamp, Int(image.encodedWidth), Int(image.encodedHeight), captureNs)
        let unit = [UInt8](image.buffer)
        image.buffer = Data(CaptureStamp.insert(unit, CaptureStamp.sei(stamp, stamps.elapsedUs(captureNs))))
    }

    private func report(_ body: @escaping @MainActor (SkydivePeerEvents) -> Void) {
        let closed = closedFlag
        onMain { [weak self] in
            guard !closed.value, let events = self?.events else { return }
            body(events)
        }
    }
}

extension SkydivePeer: RTCPeerConnectionDelegate {
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        switch newState {
        case .failed: report { $0.peerLost("Connection failed") }
        case .closed: report { $0.peerLost("Connection closed") }
        case .disconnected: report { $0.peerWobble(down: true) }
        case .connected: report { $0.peerWobble(down: false) }
        default: break
        }
    }
}

extension SkydivePeer: RTCDataChannelDelegate {
    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        if dataChannel.readyState == .closed { report { $0.peerLost("Data channel closed") } }
    }

    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        if buffer.isBinary { return }
        if buffer.data.count > 65_536 { return report { $0.peerLost("Oversized message") } }
        let text = String(decoding: buffer.data, as: UTF8.self)
        report { $0.peerMessage(text) }
    }
}

/// A thread-safe boolean.
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false
    var value: Bool {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// Capture times of recent frames. WebRTC smooths frame timestamps on the way to the encoder;
/// this maps an encoded picture back to the moment its screenshot was really taken.
final class RecentCaptures: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [Int64] = []

    func add(_ ns: Int64) {
        lock.withLock {
            list.append(ns)
            if list.count > 64 { list.removeFirst(list.count - 64) }
        }
    }

    func nearest(to ns: Int64) -> Int64 {
        lock.withLock {
            guard let best = list.min(by: { abs($0 - ns) < abs($1 - ns) }), abs(best - ns) < 60_000_000 else { return ns }
            return best
        }
    }
}

/// Offers only H.264, and stamps every encoded picture on its way out.
final class StampingEncoderFactory: NSObject, RTCVideoEncoderFactory {
    private let inner = RTCDefaultVideoEncoderFactory()
    var stamp: (RTCEncodedImage) -> Void = { _ in }

    func createEncoder(_ info: RTCVideoCodecInfo) -> RTCVideoEncoder? {
        guard let encoder = inner.createEncoder(info) else { return nil }
        return StampingEncoder(inner: encoder, stamp: { [weak self] in self?.stamp($0) })
    }

    func supportedCodecs() -> [RTCVideoCodecInfo] {
        inner.supportedCodecs().filter { $0.name.caseInsensitiveCompare("H264") == .orderedSame }
    }
}

private final class StampingEncoder: NSObject, RTCVideoEncoder {
    private let inner: RTCVideoEncoder
    private let stamp: (RTCEncodedImage) -> Void

    init(inner: RTCVideoEncoder, stamp: @escaping (RTCEncodedImage) -> Void) {
        self.inner = inner
        self.stamp = stamp
    }

    func setCallback(_ callback: RTCVideoEncoderCallback?) {
        guard let callback else { return inner.setCallback(nil) }
        let stamp = stamp
        inner.setCallback { image, info in
            stamp(image)
            return callback(image, info)
        }
    }

    func startEncode(with settings: RTCVideoEncoderSettings, numberOfCores: Int32) -> Int {
        inner.startEncode(with: settings, numberOfCores: numberOfCores)
    }

    func release() -> Int { inner.release() }

    func encode(_ frame: RTCVideoFrame, codecSpecificInfo info: RTCCodecSpecificInfo?, frameTypes: [NSNumber]) -> Int {
        inner.encode(frame, codecSpecificInfo: info, frameTypes: frameTypes)
    }

    func setBitrate(_ bitrateKbit: UInt32, framerate: UInt32) -> Int32 { inner.setBitrate(bitrateKbit, framerate: framerate) }

    func implementationName() -> String { inner.implementationName() }

    func scalingSettings() -> RTCVideoEncoderQpThresholds? { inner.scalingSettings() }

    var resolutionAlignment: Int { inner.resolutionAlignment }

    var applyAlignmentToAllSimulcastLayers: Bool { inner.applyAlignmentToAllSimulcastLayers }

    var supportsNativeHandle: Bool { inner.supportsNativeHandle }
}
