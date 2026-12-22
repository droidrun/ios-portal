import Foundation
import NetworkExtension

/// The on-phone VPN that leads back to this phone, so the app can reach the phone's own developer services.
enum Loopback {
    static let address = "10.7.0.1"

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    private static let lock = NSLock()
    /// The last start or stop, which may still be under way. Each waits for the one before it, so a stop
    /// always comes after the start it ends, and never takes down the tunnel that follows it.
    private static var last: Task<Void, Never>?
    /// Stops asked for so far. A start gives up once one comes in after it.
    private static var stops = 0

    /// Installs the VPN the first time (iOS asks the user once) and waits until it is up.
    static func start() async throws {
        let run = lock.withLock { () -> Task<Void, Error> in
            let (before, at) = (last, stops)
            let run = Task {
                await before?.value
                try await bringUp { lock.withLock { stops } == at }
            }
            last = Task { _ = try? await run.value }
            return run
        }
        try await withTaskCancellationHandler { try await run.value } onCancel: { run.cancel() }
    }

    /// `wanted` turns false once a stop has been asked for: the stop then finds the tunnel as this left it.
    private static func bringUp(wanted: () -> Bool) async throws {
        let manager = try await NETunnelProviderManager.loadAllFromPreferences().first ?? NETunnelProviderManager()
        let proto = NETunnelProviderProtocol()
        proto.providerBundleIdentifier = (Bundle.main.bundleIdentifier ?? "com.mobilerun.autopilot") + ".tunnel"
        proto.serverAddress = "This iPhone"
        manager.protocolConfiguration = proto
        manager.localizedDescription = "Autopilot"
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
            guard wanted(), !Task.isCancelled else { throw CancellationError() }
            try manager.connection.startVPNTunnel()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Failure(errorDescription: "The on-phone VPN couldn't start: \(error.localizedDescription)")
        }
        for _ in 0..<40 {
            guard wanted() else { throw CancellationError() }
            if manager.connection.status == .connected { return }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        throw Failure(errorDescription: "The on-phone VPN didn't come up")
    }

    static func isUp() async -> Bool {
        let managers = (try? await NETunnelProviderManager.loadAllFromPreferences()) ?? []
        return managers.contains { $0.connection.status == .connected }
    }

    static func stop() {
        lock.withLock {
            stops += 1
            let before = last
            last = Task {
                await before?.value
                let managers = (try? await NETunnelProviderManager.loadAllFromPreferences()) ?? []
                managers.forEach { $0.connection.stopVPNTunnel() }
            }
        }
    }
}
