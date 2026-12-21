import NetworkExtension

/// A VPN that never leaves the phone: packets sent to 10.7.0.1 come back as if 10.7.0.1 had sent them,
/// so the phone can reach its own developer services, which refuse connections from its own addresses.
final class PacketTunnelProvider: NEPacketTunnelProvider {
    override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "10.7.0.1")
        let ipv4 = NEIPv4Settings(addresses: ["10.7.0.0"], subnetMasks: ["255.255.255.0"])
        ipv4.includedRoutes = [NEIPv4Route(destinationAddress: "10.7.0.1", subnetMask: "255.255.255.255")]
        settings.ipv4Settings = ipv4
        settings.mtu = 1500
        setTunnelNetworkSettings(settings) { error in
            if error == nil { self.pump() }
            completionHandler(error)
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        completionHandler()
    }

    /// Swaps each IPv4 packet's source and destination. The checksums stay valid: they sum both addresses.
    private func pump() {
        packetFlow.readPackets { packets, protocols in
            var out: [Data] = []
            out.reserveCapacity(packets.count)
            for var packet in packets where packet.count >= 20 && packet[0] >> 4 == 4 {
                let source = packet.subdata(in: 12..<16)
                packet.replaceSubrange(12..<16, with: packet.subdata(in: 16..<20))
                packet.replaceSubrange(16..<20, with: source)
                out.append(packet)
            }
            if !out.isEmpty { self.packetFlow.writePackets(out, withProtocols: Array(protocols.prefix(out.count))) }
            self.pump()
        }
    }
}
