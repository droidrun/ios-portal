import ActivityKit
import SwiftUI
import WidgetKit

@main
struct AutopilotIsland: WidgetBundle {
    var body: some Widget { ReplyActivity() }
}

/// ChatGPT's latest reply in the Dynamic Island. The Lock Screen only says what the activity is for: a
/// reply can quote what was on screen. iOS puts its one-time "Allow Live Activities" question under it.
struct ReplyActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ReplyAttributes.self) { _ in
            VStack(alignment: .leading, spacing: 3) {
                Label("Skydive session running", systemImage: "waveform")
                    .font(.subheadline.weight(.semibold))
                Text("Shows ChatGPT's replies in the Dynamic Island.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        } dynamicIsland: { context in
            let reply = context.state.reply
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "waveform").foregroundStyle(.secondary).padding(.leading, 8)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text("ChatGPT").font(.caption).foregroundStyle(.secondary)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(reply.isEmpty ? "Listening" : reply)
                        .font(.callout)
                        .lineLimit(4)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // Clear of the island's rounded corners.
                        .padding(.horizontal, 8)
                        .padding(.bottom, 6)
                }
            } compactLeading: {
                Image(systemName: "waveform")
            } compactTrailing: {
                Image(systemName: reply.isEmpty ? "ellipsis" : "text.bubble")
            } minimal: {
                Image(systemName: "waveform")
            }
        }
    }
}
