import CryptoKit
import Foundation
import Security

/// How the broadcast extension hands the screen to the app: BGRA frames over a connection inside the phone.
/// Any app can reach the app's loopback port, so each end first proves it holds the key the app left in the
/// keychain group only the two share. The extension asks first, so it sends the screen only to the app.
enum ScreenFrames {
    /// The short edge of the pictures a session sends.
    static let shortEdge = 540
    static let headerSize = 32
    private static let magic: UInt32 = 0x534B_5946
    private static let nonceSize = 32
    private static let proofSize = 32

    /// Where the app listens, and the key both ends prove themselves with.
    struct Ticket: Equatable {
        static let keySize = 32
        var port: UInt16
        var key: [UInt8]

        init(port: UInt16, key: [UInt8]) {
            self.port = port
            self.key = key
        }

        /// A ticket with a new random key.
        init?(port: UInt16) {
            guard let key = ScreenFrames.random(Self.keySize) else { return nil }
            self.init(port: port, key: key)
        }

        init?(_ data: Data) {
            guard data.count == 2 + Self.keySize else { return nil }
            let bytes = [UInt8](data)
            self.init(port: UInt16(bytes[0]) << 8 | UInt16(bytes[1]), key: Array(bytes[2...]))
        }

        var encoded: Data { Data([UInt8(port >> 8), UInt8(port & 0xFF)] + key) }
    }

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

    private static func random(_ count: Int) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: count)
        return SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess ? bytes : nil
    }

    // MARK: Ticket

    /// The ticket's keychain item, or nil when this build names no shared keychain group.
    private static var item: [CFString: Any]? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "AutopilotKeychainGroup") as? String,
              !group.isEmpty else { return nil }
        return [kSecClass: kSecClassGenericPassword, kSecAttrService: "com.mobilerun.autopilot.screen", kSecAttrAccessGroup: group]
    }

    /// Leaves `ticket` for the extension. False when the keychain refused it.
    static func publish(_ ticket: Ticket) -> Bool {
        guard var add = item else { return false }
        SecItemDelete(add as CFDictionary)
        add[kSecValueData] = ticket.encoded
        add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func withdraw() {
        if let item { SecItemDelete(item as CFDictionary) }
    }

    /// The app's ticket, or nil while it leaves none.
    static func ticket() -> Ticket? {
        guard var query = item else { return nil }
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return Ticket(data)
    }

    // MARK: Connection

    private static func loopback(_ port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = in_addr_t(0x7F00_0001).bigEndian
        return address
    }

    private static func with<T>(_ address: inout sockaddr_in, _ body: (UnsafeMutablePointer<sockaddr>, socklen_t) -> T) -> T {
        withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
    }

    private static func set(_ fd: Int32, _ option: Int32, _ value: Int32) {
        var value = value
        setsockopt(fd, SOL_SOCKET, option, &value, socklen_t(MemoryLayout<Int32>.size))
    }

    /// A socket listening on a free loopback port, with the port, or nil. Several connections can wait, so that
    /// a stranger's doesn't get the extension's refused.
    static func listen() -> (fd: Int32, port: UInt16)? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var address = loopback(0)
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        guard with(&address, { bind(fd, $0, $1) }) == 0, Darwin.listen(fd, 8) == 0,
              with(&address, { pointer, _ in getsockname(fd, pointer, &size) }) == 0 else {
            close(fd)
            return nil
        }
        return (fd, UInt16(bigEndian: address.sin_port))
    }

    /// A socket connected to the app at `ticket` once both ends have proved they hold its key, or -1.
    static func connect(_ ticket: Ticket) -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        set(fd, SO_NOSIGPIPE, 1)
        set(fd, SO_SNDBUF, 1 << 20)
        var address = loopback(ticket.port)
        guard with(&address, { Darwin.connect(fd, $0, $1) }) == 0, greetApp(fd, ticket.key) else {
            close(fd)
            return -1
        }
        return fd
    }

    private static func proof(_ key: [UInt8], _ who: String, _ nonce: [UInt8]) -> [UInt8] {
        Array(HMAC<SHA256>.authenticationCode(for: Array(who.utf8) + nonce, using: SymmetricKey(data: key)))
    }

    private static func proves(_ code: [UInt8], _ key: [UInt8], _ who: String, _ nonce: [UInt8]) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(code, authenticating: Array(who.utf8) + nonce, using: SymmetricKey(data: key))
    }

    /// The extension's half of the greeting: true when the other end is the app. It waits longer than the
    /// app gives a connection that says nothing, so one such can't keep it out.
    private static func greetApp(_ fd: Int32, _ key: [UInt8]) -> Bool {
        guard let mine = random(nonceSize), put(fd, mine),
              let reply = take(fd, nonceSize + proofSize, within: 3_000, while: { true }),
              proves(Array(reply[nonceSize...]), key, "app", mine) else { return false }
        return put(fd, proof(key, "extension", Array(reply[..<nonceSize])))
    }

    /// The app's half of the greeting: true when the other end is the extension.
    static func greetExtension(_ fd: Int32, _ key: [UInt8], while going: () -> Bool) -> Bool {
        guard let theirs = take(fd, nonceSize, within: 1_000, while: going), let mine = random(nonceSize),
              put(fd, mine + proof(key, "app", theirs)),
              let answer = take(fd, proofSize, within: 1_000, while: going) else { return false }
        return proves(answer, key, "extension", mine)
    }

    private static func put(_ fd: Int32, _ bytes: [UInt8]) -> Bool {
        bytes.withUnsafeBytes { writeAll(fd, $0.baseAddress!, $0.count) }
    }

    /// `count` bytes, or nil when they don't come within about `ms`.
    private static func take(_ fd: Int32, _ count: Int, within ms: UInt64, while going: () -> Bool) -> [UInt8]? {
        let until = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + ms * 1_000_000
        var bytes = [UInt8](repeating: 0, count: count)
        let done = bytes.withUnsafeMutableBytes {
            readAll(fd, $0.baseAddress!, count) { going() && clock_gettime_nsec_np(CLOCK_UPTIME_RAW) < until }
        }
        return done ? bytes : nil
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
