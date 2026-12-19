import ActivityKit
import UIKit

/// Shows ChatGPT's replies in the Dynamic Island while a session runs, on phones that have one.
@MainActor
final class ReplyIsland {
    private var activity: Activity<ReplyAttributes>?

    /// Phones with a Dynamic Island keep more room above the screen's content than any other iPhone.
    static var available: Bool {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        return (scene?.keyWindow?.safeAreaInsets.top ?? 0) > 50 && ActivityAuthorizationInfo().areActivitiesEnabled
    }

    /// What the island shows for a reply: one paragraph, short enough to fit.
    static func shown(_ reply: String) -> String {
        let words = reply.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return words.count > maxChars ? words.prefix(maxChars - 1) + "…" : words
    }

    /// iOS only lets an app in front start one; replies then update it from the background.
    func start() {
        guard activity == nil, Self.available else { return }
        activity = try? Activity.request(attributes: ReplyAttributes(), content: content(""))
    }

    func show(_ reply: String) {
        guard let activity else { return }
        let content = content(Self.shown(reply))
        // The alert is what opens the island for a few seconds; its sound file is silence.
        let alert = AlertConfiguration(title: "ChatGPT", body: "New reply", sound: .named("silence.caf"))
        Task { await activity.update(content, alertConfiguration: alert) }
    }

    func end() {
        guard let activity else { return }
        self.activity = nil
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    /// Ends what a run of the app that was killed left in the island.
    static func endLeftovers() {
        Task {
            for activity in Activity<ReplyAttributes>.activities { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }

    private func content(_ reply: String) -> ActivityContent<ReplyAttributes.ContentState> {
        ActivityContent(state: .init(reply: reply), staleDate: nil)
    }

    private static let maxChars = 220
}
