import Accelerate
import CoreMedia
import Foundation
import VideoToolbox

/// Decodes the phone's screen stream and keeps the newest picture. Thread-safe.
final class ScreenDecoder: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.mobilerun.skydive.decode", qos: .userInitiated)
    private var parameters: [Data] = []
    private var format: CMVideoFormatDescription?
    private var session: VTDecompressionSession?
    private let lock = NSLock()
    private var newest: (buffer: CVPixelBuffer, ns: Int64)?
    private var brokenAtNs = Int64.min

    /// The decoder lost its place (iOS takes it away when the app leaves the screen) and can only go on from a
    /// whole picture: the stream has to be restarted.
    var onBroken: () -> Void = {}

    /// One whole picture from the stream.
    func push(_ picture: Data) {
        let arrived = uptimeNs()
        queue.async { self.decode(picture, arrived) }
    }

    func reset() {
        queue.async {
            if let s = self.session { VTDecompressionSessionInvalidate(s) }
            self.session = nil
            self.format = nil
            self.parameters = []
        }
        lock.withLock { newest = nil }
    }

    /// The newest picture no older than `maxAgeNs`: its top-left `crop` pixels, scaled to `shortEdge`.
    func frame(crop: CGSize, shortEdge: Int, maxAgeNs: Int64) -> RunnerClient.Frame? {
        guard let (buffer, ns) = lock.withLock({ newest }), uptimeNs() - ns <= maxAgeNs else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        // The stream pads the screen out to the encoder's block size.
        let w = min(CVPixelBufferGetWidth(buffer), crop.width > 0 ? Int(crop.width) : .max)
        let h = min(CVPixelBufferGetHeight(buffer), crop.height > 0 ? Int(crop.height) : .max)
        guard w > 0, h > 0 else { return nil }
        let scale = Double(shortEdge) / Double(min(w, h))
        let outW = max(2, Int((Double(w) * scale).rounded())), outH = max(2, Int((Double(h) * scale).rounded()))
        var source = vImage_Buffer(data: base, height: vImagePixelCount(h), width: vImagePixelCount(w),
                                   rowBytes: CVPixelBufferGetBytesPerRow(buffer))
        var pixels = Data(count: outW * outH * 4)
        let ok = pixels.withUnsafeMutableBytes { out -> Bool in
            var target = vImage_Buffer(data: out.baseAddress, height: vImagePixelCount(outH), width: vImagePixelCount(outW),
                                       rowBytes: outW * 4)
            return vImageScale_ARGB8888(&source, &target, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError
        }
        return ok ? RunnerClient.Frame(pixels: pixels, width: outW, height: outH, stride: outW * 4, captureNs: ns) : nil
    }

    private func decode(_ picture: Data, _ arrived: Int64) {
        let units = AnnexB.units(picture)
        let sets = [AnnexB.vps, AnnexB.sps, AnnexB.pps].compactMap { kind in units.first { AnnexB.kind($0) == kind } }
        if sets.count == 3, sets != parameters { configure(sets) }
        let slices = units.filter(AnnexB.isPicture)
        guard let session, let format, !slices.isEmpty else { return }
        let payload = AnnexB.lengthPrefixed(slices)
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: payload.count, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: payload.count,
                                                 flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
              let block,
              payload.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: payload.count) }) == noErr
        else { return }
        var sample: CMSampleBuffer?
        var size = payload.count
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
                                        sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1,
                                        sampleSizeArray: &size, sampleBufferOut: &sample) == noErr, let sample else { return }
        let sent = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { [weak self] status, _, image, _, _ in
            guard let self else { return }
            guard status == noErr, let image else { return self.queue.async { self.broke() } }
            self.lock.withLock { self.newest = (image, arrived) }
        }
        if sent != noErr { broke() }
    }

    /// Drops the decoder and asks for a restart, at most every two seconds.
    private func broke() {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        format = nil
        parameters = []
        let now = uptimeNs()
        guard brokenAtNs == Int64.min || now - brokenAtNs > 2_000_000_000 else { return }
        brokenAtNs = now
        onBroken()
    }

    private func configure(_ sets: [Data]) {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        format = nil
        let arrays = sets.map { [UInt8]($0) }
        var made: CMVideoFormatDescription?
        let status = arrays[0].withUnsafeBufferPointer { vps in
            arrays[1].withUnsafeBufferPointer { sps in
                arrays[2].withUnsafeBufferPointer { pps in
                    let pointers = [vps.baseAddress!, sps.baseAddress!, pps.baseAddress!]
                    let sizes = [vps.count, sps.count, pps.count]
                    return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                        allocator: nil, parameterSetCount: 3, parameterSetPointers: pointers, parameterSetSizes: sizes,
                        nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &made)
                }
            }
        }
        guard status == noErr, let made else { return }
        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        var created: VTDecompressionSession?
        guard VTDecompressionSessionCreate(allocator: nil, formatDescription: made, decoderSpecification: nil,
                                           imageBufferAttributes: attrs as CFDictionary, outputCallback: nil,
                                           decompressionSessionOut: &created) == noErr else { return }
        session = created
        format = made
        parameters = sets
    }
}
