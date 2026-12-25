import AppIntents

/// Starts a session from outside the app: from Siri, the Shortcuts app, the Action button, or a phrase of the
/// user's own in Settings → Accessibility → Vocal Shortcuts. An app can't listen for a phrase itself.
struct StartSkydive: AppIntent {
    static let title: LocalizedStringResource = "Start Skydive"
    static let description = IntentDescription("Opens Autopilot and starts talking to ChatGPT.")
    /// iOS gives the microphone, and the sheet that shares the screen, only to an app that is open.
    static let openAppWhenRun = true

    @Dependency private var skydive: SkydiveController

    @MainActor
    func perform() async -> some IntentResult {
        skydive.startAsked = true
        return .result()
    }
}

struct AutopilotShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartSkydive(),
            phrases: [
                "Start \(.applicationName)",
                "Start Skydive with \(.applicationName)",
                "Talk to ChatGPT with \(.applicationName)",
            ],
            shortTitle: "Start Skydive",
            systemImageName: "mic.fill"
        )
    }
}
