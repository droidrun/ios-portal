import Network

/// Which networks the phone has. Asked for by kind, so the app's own VPN doesn't hide them.
enum PhoneNetwork {
    /// The phone has cellular and no Wi-Fi.
    static func onlyCellular() async -> Bool {
        if await has(.wifi) { return false }
        return await has(.cellular)
    }

    private static func has(_ kind: NWInterface.InterfaceType) async -> Bool {
        for await path in NWPathMonitor(requiredInterfaceType: kind) { return path.status == .satisfied }
        return false
    }

    /// Waits until one of `kinds` is there, or with `up` false until one is gone. False after `limit`.
    static func wait(for kinds: [NWInterface.InterfaceType], up: Bool, limit: Duration) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            for kind in kinds {
                group.addTask {
                    for await path in NWPathMonitor(requiredInterfaceType: kind) where (path.status == .satisfied) == up { return true }
                    return false
                }
            }
            group.addTask {
                try? await Task.sleep(for: limit)
                return false
            }
            defer { group.cancelAll() }
            return await group.next() ?? false
        }
    }
}
