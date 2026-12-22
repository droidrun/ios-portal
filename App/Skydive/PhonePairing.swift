#if !targetEnvironment(simulator)
import AVFAudio
import Foundation
import UIKit
import UserNotifications

/// Pairs this iPhone with the app on the phone itself, from iOS 27, in place of scripts/pair.sh: the app
/// waits as a computer the phone can pair with, and the user taps Pair with Autopilot in
/// Settings → Privacy & Security → Developer Mode and types the code the app shows.
@MainActor
final class PhonePairing: ObservableObject {
    enum State: Equatable {
        case idle
        /// `code` is set once Settings asks for it; `retry` after a try that didn't finish.
        case waiting(code: String?, retry: Bool)
        case failed(String)
    }

    @Published private(set) var state = State.idle

    nonisolated static var available: Bool {
        ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0))
    }

    private static let serviceType = "_remotepairing-pairable-host._tcp."
    private static let longest: Int64 = 10 * 60 * 1000

    private var pairing: OpaquePointer?
    private var service: NetService?
    private var silence: AVAudioPlayer?
    private var giveUp: (() -> Void)?
    private var paired: (() -> Void)?

    /// Waits for Settings to pair; `paired` runs once the pairing file is saved.
    func start(paired: @escaping () -> Void) {
        guard pairing == nil else { return }
        // The pairing is named after the app, as scripts/pair.sh names it, so it replaces that one.
        let identity = "skydive \(Bundle.main.bundleIdentifier ?? "com.mobilerun.autopilot")"
        guard let p = sd_pair_new("Autopilot", identity) else { return state = .failed("Couldn't get ready to pair") }
        pairing = p
        self.paired = paired
        advertise(p)
        keepRunning()
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        state = .waiting(code: nil, retry: false)
        giveUp = onMain(after: Self.longest) { [weak self] in self?.cancel() }

        let path = DirectControl.pairingFile.path
        let ctx = Unmanaged.passRetained(self).toOpaque()
        let pointer = UInt(bitPattern: p)
        Thread.detachNewThread {
            var err = [CChar](repeating: 0, count: 512)
            let code = sd_pair_wait(OpaquePointer(bitPattern: pointer), path, ctx, { ctx, text in
                guard let ctx, let text else { return }
                let code = String(cString: text)
                onMain { Unmanaged<PhonePairing>.fromOpaque(ctx).takeUnretainedValue().show(code) }
            }, { ctx, _ in
                guard let ctx else { return }
                onMain { Unmanaged<PhonePairing>.fromOpaque(ctx).takeUnretainedValue().retry() }
            }, &err, err.count)
            let why = String(cString: err)
            onMain { Unmanaged<PhonePairing>.fromOpaque(ctx).takeRetainedValue().finish(code == 0, why) }
        }
    }

    func cancel() {
        if let pairing { sd_pair_cancel(pairing) }
    }

    /// Lists the app where Settings looks for computers to pair with.
    private func advertise(_ p: OpaquePointer) {
        var record: [String: Data] = [:]
        for line in String(cString: sd_pair_txt(p)).split(separator: "\n") {
            guard let eq = line.firstIndex(of: "=") else { continue }
            record[String(line[..<eq])] = Data(line[line.index(after: eq)...].utf8)
        }
        let service = NetService(domain: "local.", type: Self.serviceType, name: String(cString: sd_pair_service(p)),
                                 port: Int32(sd_pair_port(p)))
        service.setTXTRecord(NetService.data(fromTXTRecord: record))
        service.publish()
        self.service = service
    }

    /// Settings pairs while the app is in the background, where iOS would otherwise pause it within seconds.
    private func keepRunning() {
        guard let url = Bundle.main.url(forResource: "silence", withExtension: "caf") else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: .mixWithOthers)
        try? AVAudioSession.sharedInstance().setActive(true)
        silence = try? AVAudioPlayer(contentsOf: url)
        silence?.numberOfLoops = -1
        silence?.play()
    }

    private func show(_ code: String) {
        state = .waiting(code: code, retry: false)
        let note = UNMutableNotificationContent()
        note.title = "Pairing code: \(code)"
        note.body = "Type it in Settings to pair with Autopilot."
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "pairing-code", content: note, trigger: nil))
    }

    private func retry() {
        if case .waiting = state { state = .waiting(code: nil, retry: true) }
    }

    private func finish(_ ok: Bool, _ why: String) {
        service?.stop()
        service = nil
        silence?.stop()
        silence = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        giveUp?()
        giveUp = nil
        if let pairing { sd_pair_free(pairing) }
        pairing = nil
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["pairing-code"])
        if ok {
            DirectControl.guardPairingFile()
            state = .idle
            paired?()
        } else {
            state = why == "cancelled" ? .idle : .failed("Pairing stopped: \(why)")
        }
        paired = nil
    }
}
#endif
