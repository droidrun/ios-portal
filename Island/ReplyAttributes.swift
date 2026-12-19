import ActivityKit

/// The Live Activity of a session: ChatGPT's latest reply, for the Dynamic Island.
struct ReplyAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// Empty until ChatGPT has said something.
        var reply: String
    }
}
