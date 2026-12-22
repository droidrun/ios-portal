import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var skydive: SkydiveController
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 10) {
                    MobilerunMark().fill(Theme.foreground).frame(width: 26, height: 26)
                    Text("Mobilerun").font(.title2.weight(.semibold)).foregroundStyle(Theme.foreground)
                    Spacer()
                }
                .padding(.top, 8)
                SkydiveCard()
                Text("Uses your ChatGPT plan. Your screen is shared with ChatGPT only while a session runs, and you can stop it any time.")
                    .font(.footnote)
                    .foregroundStyle(Theme.muted)
            }
            .padding(20)
        }
        .background(Theme.background.ignoresSafeArea())
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await skydive.checkRunner() } }
        }
    }
}

struct SkydiveCard: View {
    @EnvironmentObject private var skydive: SkydiveController
    #if !targetEnvironment(simulator)
    @EnvironmentObject private var pairing: PhonePairing
    #endif
    @State private var showingOptions = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("ChatGPT Skydive").font(.headline).foregroundStyle(Theme.foreground)
                Spacer()
                Button {
                    showingOptions = true
                } label: {
                    Image(systemName: "gearshape").font(.body.weight(.medium)).foregroundStyle(Theme.muted)
                }
                .accessibilityLabel("Skydive options")
            }
            Text(status).font(.subheadline).foregroundStyle(Theme.muted)
            if skydive.needsSharing {
                Button("Show Start Sharing", action: skydive.askForSharing)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.foreground)
            }
            if let problem {
                Text(problem).font(.subheadline).foregroundStyle(Theme.destructive)
            }
            if skydive.phase == .live, let label = skydive.label {
                Text(label)
                    .font(.subheadline)
                    .foregroundStyle(Theme.foreground)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.secondary, in: RoundedRectangle(cornerRadius: 10))
            }
            HStack(spacing: 10) {
                Button(action: act) {
                    Text(actionTitle).font(.body.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 12)
                }
                .foregroundStyle(skydive.running ? Theme.destructiveForeground : Theme.primaryForeground)
                .background(skydive.running ? Theme.destructive : Theme.primary, in: RoundedRectangle(cornerRadius: 10))
                .disabled(!skydive.running && (pairingActive || !skydive.signingIn && skydive.signedIn && skydive.runner != .ready))
                if skydive.running {
                    Button(action: skydive.toggleMic) {
                        Image(systemName: skydive.muted ? "mic.slash.fill" : "mic.fill")
                            .font(.body.weight(.semibold)).frame(width: 48, height: 46)
                    }
                    .foregroundStyle(Theme.foreground)
                    .background(Theme.secondary, in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityLabel(skydive.muted ? "Turn microphone on" : "Turn microphone off")
                }
            }
            if skydive.needsShortcut && !skydive.running { ShortcutPanel() }
            RunnerRow()
            #if !targetEnvironment(simulator)
            if !skydive.direct && PhonePairing.available {
                PairingPanel()
            }
            #endif
        }
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.border))
        .background(BroadcastPickerHost().frame(width: 1, height: 1).opacity(0.02).allowsHitTesting(false))
        .sheet(isPresented: $showingOptions) { OptionsSheet() }
    }

    /// Pairing keeps the audio session for itself until it ends, so no session starts meanwhile.
    private var pairingActive: Bool {
        #if !targetEnvironment(simulator)
        if case .waiting = pairing.state { return true }
        #endif
        return false
    }

    private var status: String {
        if skydive.signingIn { return "Finish signing in in your browser…" }
        if pairingActive { return "Finish pairing in Settings, or cancel it, before you talk." }
        if skydive.needsSharing { return "Tap Start Sharing so ChatGPT can see your screen." }
        switch skydive.phase {
        case .connecting: return skydive.step ?? "Connecting…"
        case .live: return skydive.muted ? "Microphone off" : "Listening · ChatGPT is using your phone"
        default: break
        }
        if !skydive.signedIn { return "Talk to ChatGPT while it sees your screen and taps and types for you." }
        return skydive.email.map { "Signed in as \($0)" } ?? "Signed in with ChatGPT"
    }

    private var problem: String? {
        if case .ended(let message, let denied) = skydive.phase {
            return denied ? "This ChatGPT account doesn't have Skydive yet." : message
        }
        return skydive.signInError
    }

    private var actionTitle: String {
        if skydive.signingIn { return "Cancel" }
        if skydive.running { return "Stop" }
        return skydive.signedIn ? "Talk to ChatGPT" : "Sign in with ChatGPT"
    }

    private func act() {
        if skydive.signingIn { return skydive.cancelSignIn() }
        if skydive.running { return skydive.stop() }
        if skydive.signedIn { skydive.talk() } else { skydive.signIn() }
    }
}

struct RunnerRow: View {
    @EnvironmentObject private var skydive: SkydiveController

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(text).font(.footnote).foregroundStyle(Theme.muted)
            Spacer()
        }
    }

    private var color: Color {
        switch skydive.runner {
        case .ready: return Theme.success
        case .checking: return Theme.muted
        case .missing: return Theme.destructive
        }
    }

    private var text: String {
        switch skydive.runner {
        case .ready: return skydive.direct ? "Controls this iPhone directly" : "Control runner connected"
        case .checking: return "Checking control…"
        case .missing(let why): return why
        }
    }
}

/// How to add the shortcut that starts a session on cellular (`CellularStart`).
struct ShortcutPanel: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(Self.steps).font(.footnote).foregroundStyle(Theme.muted)
            Button("Open Shortcuts") {
                if let url = URL(string: "shortcuts://create-shortcut") { openURL(url) }
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Theme.foreground)
        }
    }

    private static let steps = """
    iOS lets Autopilot connect only while Cellular Data is off. A shortcut turns it off for a few seconds and back on. Add it once:
    1. Tap Open Shortcuts, then Edit if the new shortcut asks for a description.
    2. Search for Set Cellular Data, add it, and tap On so it says Off.
    3. Search for Connect Autopilot and add it.
    4. Add Set Cellular Data again and leave it On.
    5. Tap the name at the top, then Rename, and type \(CellularStart.shortcut).
    Then come back and tap Talk to ChatGPT. On Wi-Fi you don't need it.
    """
}

#if !targetEnvironment(simulator)
/// Pairs this iPhone from the app, from iOS 27. Older phones pair from a Mac (scripts/pair.sh).
struct PairingPanel: View {
    @EnvironmentObject private var skydive: SkydiveController
    @EnvironmentObject private var pairing: PhonePairing
    var again = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch pairing.state {
            case .waiting(let code, let retry):
                Text(retry ? "That try didn't finish. Tap Pair with Autopilot again." : Self.steps)
                    .font(.footnote)
                    .foregroundStyle(Theme.muted)
                if let code {
                    Text(code).font(.title2.monospacedDigit().weight(.semibold)).foregroundStyle(Theme.foreground)
                }
                Button("Cancel", action: pairing.cancel)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.foreground)
            case .idle, .failed:
                Button(again ? "Pair this iPhone again" : "Pair this iPhone") {
                    pairing.start { Task { await skydive.checkRunner() } }
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.foreground)
                // Pairing plays silence to keep running, which would take the microphone from a session.
                .disabled(skydive.running)
                if case .failed(let why) = pairing.state {
                    Text(why).font(.footnote).foregroundStyle(Theme.destructive)
                }
            }
        }
    }

    private static let steps = "Open Settings → Privacy & Security → Developer Mode and tap Pair with Autopilot, then type the code a notification shows. If Developer Mode is off, turn it on there first: the iPhone restarts, then tap Pair this iPhone again."
}
#endif

struct OptionsSheet: View {
    @EnvironmentObject private var skydive: SkydiveController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("How hard ChatGPT thinks") {
                    Picker("Effort", selection: $skydive.effort) {
                        Text("Fast").tag("low")
                        Text("Balanced").tag("medium")
                        Text("Thorough").tag("high")
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                Section {
                    Toggle("Read replies aloud", isOn: $skydive.speakReplies)
                } footer: {
                    Text("When this is off, replies are only shown on screen.")
                }
                Section {
                    Picker("While ChatGPT speaks", selection: $skydive.keepListening) {
                        Text("Keep listening").tag(true)
                        Text("Pause the microphone").tag(false)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    .disabled(!skydive.speakReplies)
                } header: {
                    Text("While ChatGPT speaks")
                } footer: {
                    Text("Keep listening lets you interrupt ChatGPT. If ChatGPT starts answering its own voice, pause the microphone instead: it then hears nothing until a reply ends.")
                }
                if ReplyIsland.available {
                    Section {
                        Toggle("Show replies in the Dynamic Island", isOn: $skydive.islandReplies)
                    } footer: {
                        Text("Each reply opens the Dynamic Island for a few seconds. The first time, iOS asks on the Lock Screen whether to allow Live Activities from Autopilot: this is what it is for.")
                    }
                }
                #if !targetEnvironment(simulator)
                if skydive.direct && PhonePairing.available {
                    Section {
                        PairingPanel(again: true)
                    } footer: {
                        Text("Pair again if Autopilot can no longer control this iPhone, as after you change its passcode.")
                    }
                }
                #endif
                if skydive.signedIn {
                    Section {
                        Button("Sign out", role: .destructive) {
                            skydive.signOut()
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle("Skydive options")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Close") { dismiss() } }
            }
        }
    }
}
