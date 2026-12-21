import Foundation

/// How the broadcast extension hands the screen to the app: BGRA frames over a socket in the folder the
/// two share.
enum ScreenFrames {
    /// The short edge of the pictures a session sends.
    static let shortEdge = 540
    static let headerSize = 32
    private static let magic: UInt32 = 0x534B_5946

    struct Header: Equatable {
        var width: Int
        var height: Int
        var stride: Int
        /// When the screen looked like this, on the clock both processes read (CLOCK_UPTIME_RAW).
        var captureNs: Int64

        var length: Int { stride * height }

        func encoded() -> [UInt8] {
            var out = [UInt8]()
            out.reserveCapacity(ScreenFrames.headerSize)
            for value in [ScreenFrames.magic, UInt32(width), UInt32(height), UInt32(stride)] {
                withUnsafeBytes(of: value.littleEndian) { out.append(contentsOf: $0) }
            }
            withUnsafeBytes(of: captureNs.littleEndian) { out.append(contentsOf: $0) }
            out.append(contentsOf: [UInt8](repeating: 0, count: ScreenFrames.headerSize - out.count))
            return out
        }

        init(width: Int, height: Int, stride: Int, captureNs: Int64) {
            self.width = width
            self.height = height
            self.stride = stride
            self.captureNs = captureNs
        }

        /// Nil for anything that isn't the start of a frame of a believable size.
        init?(_ bytes: [UInt8]) {
            guard bytes.count == ScreenFrames.headerSize else { return nil }
            func word(_ at: Int) -> UInt32 {
                bytes[at..<at + 4].enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) }
            }
            guard word(0) == ScreenFrames.magic else { return nil }
            let width = Int(word(4)), height = Int(word(8)), stride = Int(word(12))
            guard (2...4096).contains(width), (2...4096).contains(height), (width * 4...width * 4 + 256).contains(stride) else { return nil }
            let stamp = bytes[16..<24].enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << (8 * UInt64($1.offset)) }
            self.init(width: width, height: height, stride: stride, captureNs: Int64(bitPattern: stamp))
        }
    }

    /// The size a `width` by `height` screen is sent at: scaled down until its short edge is `shortEdge`.
    static func size(width: Int, height: Int, shortEdge: Int = shortEdge) -> (width: Int, height: Int) {
        let scale = min(1, Double(shortEdge) / Double(max(1, min(width, height))))
        return (max(2, Int((Double(width) * scale).rounded())), max(2, Int((Double(height) * scale).rounded())))
    }

    /// Where the app listens, or nil when the app and the extension share no folder.
    static var socketPath: String? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "AutopilotGroup") as? String,
              let folder = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        return folder.appendingPathComponent("screen").path
    }

    private static func address(_ path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        // Zero-filled, so the path stays terminated as long as it leaves a byte free.
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return address
    }

    private static func with<T>(_ address: sockaddr_un, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
        var address = address
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    private static func set(_ fd: Int32, _ option: Int32, _ value: Int32) {
        var value = value
        setsockopt(fd, SOL_SOCKET, option, &value, socklen_t(MemoryLayout<Int32>.size))
    }

    /// A socket listening at `path`, or -1.
    static func listen(at path: String) -> Int32 {
        guard let address = address(path) else { return -1 }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        unlink(path)
        guard with(address, { bind(fd, $0, $1) }) == 0, Darwin.listen(fd, 1) == 0 else {
            close(fd)
            return -1
        }
        return fd
    }

    /// A socket connected to the app, or -1 when it isn't listening.
    static func connect(to path: String) -> Int32 {
        guard let address = address(path) else { return -1 }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        set(fd, SO_NOSIGPIPE, 1)
        set(fd, SO_SNDBUF, 1 << 20)
        guard with(address, { Darwin.connect(fd, $0, $1) }) == 0 else {
            close(fd)
            return -1
        }
        return fd
    }

    /// The next connection to `listener`, or -1 if none came within `ms`.
    static func accept(_ listener: Int32, within ms: Int32) -> Int32 {
        guard readable(listener, within: ms) else { return -1 }
        let fd = Darwin.accept(listener, nil, nil)
        guard fd >= 0 else { return -1 }
        set(fd, SO_NOSIGPIPE, 1)
        set(fd, SO_RCVBUF, 4 << 20)
        return fd
    }

    static func readable(_ fd: Int32, within ms: Int32) -> Bool {
        var poll = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        return Darwin.poll(&poll, 1, ms) > 0
    }

    static func writeAll(_ fd: Int32, _ bytes: UnsafeRawPointer, _ count: Int) -> Bool {
        var done = 0
        while done < count {
            let n = write(fd, bytes + done, count - done)
            if n > 0 { done += n } else if n < 0 && errno == EINTR { continue } else { return false }
        }
        return true
    }

    /// Fills `bytes`. False when the other side closed, or `going` turned false while waiting.
    static func readAll(_ fd: Int32, _ bytes: UnsafeMutableRawPointer, _ count: Int, while going: () -> Bool) -> Bool {
        var done = 0
        while done < count {
            guard going() else { return false }
            guard readable(fd, within: 250) else { continue }
            let n = read(fd, bytes + done, count - done)
            if n > 0 { done += n } else if n < 0 && (errno == EINTR || errno == EAGAIN) { continue } else { return false }
        }
        return true
    }
}
