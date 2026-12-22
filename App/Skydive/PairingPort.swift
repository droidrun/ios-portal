#if !targetEnvironment(simulator)
import dnssd
import Foundation

/// The port of this phone's pairing service, where direct control starts. iOS gives the service the next free
/// port, usually 49152, and says which only over Bonjour.
final class PairingPort {
    private static let queue = DispatchQueue(label: "skydive.pairing-port")

    private var refs: [DNSServiceRef] = []
    private var answer: CheckedContinuation<UInt16?, Never>?

    /// Nil when the phone doesn't say within two seconds.
    static func find() async -> UInt16? {
        await withCheckedContinuation { c in queue.async { PairingPort().search(c) } }
    }

    private func search(_ c: CheckedContinuation<UInt16?, Never>) {
        answer = c
        // Released in `finish`, once no callback can come any more.
        let ctx = Unmanaged.passRetained(self).toOpaque()
        var ref: DNSServiceRef?
        // Other phones on the network list the same service; on the loopback interface there is only this one.
        let code = DNSServiceBrowse(&ref, 0, if_nametoindex("lo0"), "_remotepairing._tcp", "local.", { _, flags, interface, error, name, type, domain, ctx in
            guard error == kDNSServiceErr_NoError, flags & kDNSServiceFlagsAdd != 0, let name, let type, let domain, let ctx else { return }
            Unmanaged<PairingPort>.fromOpaque(ctx).takeUnretainedValue().resolve(interface, name, type, domain)
        }, ctx)
        guard keep(ref, code) else { return finish(nil) }
        Self.queue.asyncAfter(deadline: .now() + 2) { self.finish(nil) }
    }

    private func resolve(_ interface: UInt32, _ name: UnsafePointer<CChar>, _ type: UnsafePointer<CChar>, _ domain: UnsafePointer<CChar>) {
        guard answer != nil else { return }
        var ref: DNSServiceRef?
        let code = DNSServiceResolve(&ref, 0, interface, name, type, domain, { _, _, _, error, _, _, port, _, _, ctx in
            guard error == kDNSServiceErr_NoError, let ctx else { return }
            Unmanaged<PairingPort>.fromOpaque(ctx).takeUnretainedValue().finish(UInt16(bigEndian: port))
        }, Unmanaged.passUnretained(self).toOpaque())
        _ = keep(ref, code)
    }

    private func keep(_ ref: DNSServiceRef?, _ code: DNSServiceErrorType) -> Bool {
        guard code == kDNSServiceErr_NoError, let ref else { return false }
        refs.append(ref)
        return DNSServiceSetDispatchQueue(ref, Self.queue) == kDNSServiceErr_NoError
    }

    private func finish(_ port: UInt16?) {
        guard let answer else { return }
        self.answer = nil
        answer.resume(returning: port)
        Self.queue.async { [self] in
            refs.forEach { DNSServiceRefDeallocate($0) }
            Unmanaged.passUnretained(self).release()
        }
    }
}
#endif
