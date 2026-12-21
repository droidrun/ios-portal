import CoreMedia
import ReplayKit
import VideoToolbox

/// Sends the screen to the app as video while a Skydive session runs. The app listens only during a
/// session, so the sharing ends with it.
final class SampleHandler: RPBroadcastSampleHandler {
    /// iOS offers 60 frames a second while something moves. ChatGPT gains nothing from more than half.
    private static let everyNs: Int64 = 1_000_000_000 / 30

    private let work = DispatchQueue(label: "com.mobilerun.autopilot.broadcast")
    private let lock = NSLock()
    /// The newest frame not sent yet. A newer one replaces it, so a slow reader costs frames, not memory.
    private var waiting: (image: CVPixelBuffer, captureNs: Int64)?
    private var draining = false
    private var over = false
    // The rest is only touched on `work`.
    private var fd: Int32 = -1
    private var sentNs: Int64 = 0
    private var scaler: VTPixelTransferSession?
    private var pool: CVPixelBufferPool?
    private var poolSize = (0, 0)

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        work.async { [self] in
            guard let path = ScreenFrames.socketPath else { return finish("this build can't receive the screen.") }
            // The app listens from the moment it shows the Start Sharing sheet.
            for _ in 0..<15 {
                fd = ScreenFrames.connect(to: path)
                if fd >= 0 || lock.withLock({ over }) { break }
                usleep(200_000)
            }
            guard fd >= 0 else { return finish("no session is running. Tap Talk to ChatGPT in iOS Autopilot first.") }
            let socket = fd
            Thread.detachNewThread { [weak self] in
                // The app sends nothing: this returns when it closes its end.
                var byte: UInt8 = 0
                while read(socket, &byte, 1) > 0 {}
                self?.finish(nil)
            }
        }
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video, let image = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let now = Int64(clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
        let shown = CMTimeConvertScale(CMSampleBufferGetPresentationTimeStamp(sampleBuffer), timescale: 1_000_000_000,
                                       method: .default).value
        // A frame's own time is on the clock the app reads. One that isn't gets the time it arrived.
        let captureNs = shown <= now && now - shown < 1_000_000_000 ? shown : now
        lock.lock()
        waiting = (image, captureNs)
        let start = !draining && !over
        if start { draining = true }
        lock.unlock()
        if start { work.async { [self] in drain() } }
    }

    override func broadcastFinished() {
        lock.withLock {
            over = true
            waiting = nil
        }
        work.async { [self] in hangUp() }
    }

    private func drain() {
        while true {
            // The frame sent is the newest one when its turn comes.
            let early = sentNs + Self.everyNs - Int64(clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
            if early > 0 { usleep(UInt32(early / 1000)) }
            lock.lock()
            guard let next = waiting, !over, fd >= 0 else {
                draining = false
                lock.unlock()
                return
            }
            waiting = nil
            lock.unlock()
            sentNs = Int64(clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
            if !send(next.image, next.captureNs) { return finish(nil) }
        }
    }

    private func send(_ image: CVPixelBuffer, _ captureNs: Int64) -> Bool {
        let size = ScreenFrames.size(width: CVPixelBufferGetWidth(image), height: CVPixelBufferGetHeight(image))
        // A frame that can't be scaled is skipped: the next one may be fine.
        guard let small = scaled(image, size.width, size.height) else { return true }
        CVPixelBufferLockBaseAddress(small, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(small, .readOnly) }
        guard let pixels = CVPixelBufferGetBaseAddress(small) else { return true }
        let header = ScreenFrames.Header(width: size.width, height: size.height, stride: CVPixelBufferGetBytesPerRow(small),
                                         captureNs: captureNs)
        return header.encoded().withUnsafeBytes { ScreenFrames.writeAll(fd, $0.baseAddress!, $0.count) }
            && ScreenFrames.writeAll(fd, pixels, header.length)
    }

    private func scaled(_ image: CVPixelBuffer, _ width: Int, _ height: Int) -> CVPixelBuffer? {
        if scaler == nil { VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &scaler) }
        if pool == nil || poolSize != (width, height) {
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey: width,
                kCVPixelBufferHeightKey: height,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            ]
            pool = nil
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
            poolSize = (width, height)
        }
        guard let scaler, let pool else { return nil }
        var out: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out) == kCVReturnSuccess, let out,
              VTPixelTransferSessionTransferImage(scaler, from: image, to: out) == noErr else { return nil }
        return out
    }

    private func hangUp() {
        guard fd >= 0 else { return }
        shutdown(fd, SHUT_RDWR)
        close(fd)
        fd = -1
    }

    /// Ends the sharing. With a reason, iOS shows it after "Live Broadcast to iOS Autopilot has stopped due to:".
    /// A session that simply ended gives none, so nothing that looks like a failure comes up.
    private func finish(_ why: String?) {
        let first = lock.withLock { () -> Bool in
            defer {
                over = true
                waiting = nil
            }
            return !over
        }
        guard first else { return }
        work.async { [self] in hangUp() }
        guard let why else {
            // With no error iOS ends the sharing without its alert, about 5 s later. Swift can't pass none directly.
            perform(#selector(finishBroadcastWithError(_:)), with: nil)
            return
        }
        finishBroadcastWithError(NSError(domain: "com.mobilerun.autopilot", code: 1, userInfo: [NSLocalizedFailureReasonErrorKey: why]))
    }
}
