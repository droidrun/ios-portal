import Foundation
import NetworkExtension

/// The on-phone VPN that leads back to this phone, so the app can reach the phone's own developer services.
enum Loopback {
    static let address = "10.7.0.1"

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    private static let lock = NSLock()
    private static var leftover: Task<Void, Never>?

    /// Stops a tunnel left up by a run of the app that was killed, when the app starts. `start()` waits for it.
    static func stopLeftover() {
        let task = Task {
            let managers = (try? await NETunnelProviderManager.loadAllFromPreferences()) ?? []
            managers.forEach { $0.connection.stopVPNTunnel() }
        }
        lock.withLock { leftover = task }
    }

    /// Installs the VPN the first time (iOS asks the user once) and waits until it is up.
    static func start() async throws {
        await lock.withLock { leftover }?.value
        let manager = try await NETunnelProviderManager.loadAllFromPreferences().first ?? NETunnelProviderManager()
        let proto = NETunnelProviderProtocol()
        proto.providerBundleIdentifier = (Bundle.main.bundleIdentifier ?? "com.mobilerun.skydive") + ".tunnel"
        proto.serverAddress = "This iPhone"
        manager.protocolConfiguration = proto
        manager.localizedDescription = "iOS Portal"
        manager.isEnabled = true
        do {
            try await manager.saveToPreferences()
            try await manager.loadFromPreferences()
            // A tunnel left up by a run of the app that was killed may carry nothing any more: start a new one.
            if manager.connection.status != .disconnected && manager.connection.status != .invalid {
                manager.connection.stopVPNTunnel()
                var waits = 0
                while manager.connection.status != .disconnected && waits < 30 {
                    try await Task.sleep(nanoseconds: 100_000_000)
                    waits += 1
                }
            }
            try manager.connection.startVPNTunnel()
        } catch {
            throw Failure(errorDescription: "Skydive's on-phone VPN couldn't start: \(error.localizedDescription)")
        }
        for _ in 0..<40 {
            if manager.connection.status == .connected { return }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        throw Failure(errorDescription: "Skydive's on-phone VPN didn't come up")
    }

    static func stop() {
        Task {
            let managers = (try? await NETunnelProviderManager.loadAllFromPreferences()) ?? []
            managers.forEach { $0.connection.stopVPNTunnel() }
        }
    }
}
