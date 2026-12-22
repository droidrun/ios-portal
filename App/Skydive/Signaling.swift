import Foundation

/// Opens a Skydive session: posts the local WebRTC offer and returns the server's answer.
enum Signaling {
    private static let url = URL(string: "https://chatgpt.com/realtime/sd")!

    struct Answer {
        let sessionId: String
        let sdp: String
    }

    struct Refused: LocalizedError {
        let accessDenied: Bool
        let unauthorized: Bool
        let message: String
        var errorDescription: String? { message }
    }

    /// ChatGPT is offered drawing only where the user lets it draw (`DrawingWindow`).
    static func body(offerSdp: String, effort: String, draws: Bool) -> JSON {
        [
            "session": [
                "type": "skydive",
                "computer": [
                    "platform": "macos",
                    "reasoning_effort": effort,
                    "command_extensions": ["hangup"],
                    "timing": ["sleep_mode": "relative", "client_monotonic": true, "client_action_freshness": true],
                    "keyboard": ["keys": [Any](), "symbolic_hotkeys": [Any]()],
                    "drawing": ["supported": draws ? ["ink"] : []],
                    "previews": [Any](),
                ] as JSON,
                "input": [Any](),
            ] as JSON,
            "transport": ["type": "webrtc", "dcid": 0, "sdp": offerSdp] as JSON,
        ]
    }

    static func open(accessToken: String, offerSdp: String, effort: String, draws: Bool, userAgent: String) async throws -> Answer {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(Json.string(body(offerSdp: offerSdp, effort: effort, draws: draws)).utf8)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request, delegate: NoRedirects())
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw Refused(accessDenied: false, unauthorized: false, message: "Could not reach ChatGPT")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let text = status == 400 ? String(decoding: data.prefix(8 * 1024), as: UTF8.self) : ""
            throw refusal(status, text)
        }
        return try parseAnswer(String(decoding: data.prefix(128 * 1024), as: UTF8.self))
    }

    static func parseAnswer(_ text: String) throws -> Answer {
        let bad = Refused(accessDenied: false, unauthorized: false, message: "Unexpected answer from ChatGPT")
        guard let root = Json.parse(text) else { throw bad }
        let transport = root.obj("transport")
        let id = root.obj("session")?.str("id") ?? ""
        let sdp = transport?.str("sdp") ?? ""
        let dcid = transport?["dcid"]
        let dcidOk = dcid == nil || dcid is NSNull || Json.number(dcid) == 0
        guard transport?.str("type") == "webrtc", !id.isEmpty, id.count <= 256, sdp.hasPrefix("v=0"), dcidOk else { throw bad }
        return Answer(sessionId: id, sdp: sdp)
    }

    /// Never surfaces the body itself: it can echo the request.
    static func refusal(_ status: Int, _ body: String) -> Refused {
        let noAccess = "This ChatGPT account doesn't have Skydive"
        switch status {
        case 401: return Refused(accessDenied: false, unauthorized: true, message: "ChatGPT sign-in expired")
        case 403: return Refused(accessDenied: true, unauthorized: false, message: noAccess)
        case 400 where deniesAccess(body): return Refused(accessDenied: true, unauthorized: false, message: noAccess)
        case 400 where mentionsPlatform(body): return Refused(accessDenied: false, unauthorized: false, message: "ChatGPT refused this device")
        case 429: return Refused(accessDenied: false, unauthorized: false, message: "ChatGPT is busy, try again shortly")
        default: return Refused(accessDenied: false, unauthorized: false, message: "ChatGPT couldn't start Skydive (HTTP \(status))")
        }
    }

    private static let accessPhrases = [
        "entitlement", "access denied", "no access", "not have access", "don't have access", "skydive access required",
        "forbidden", "not entitled", "permission denied", "skydive not enabled", "skydive is not enabled",
    ]

    private static func normalise(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "\u{2019}", with: "'")
    }

    private static func mentionsPlatform(_ text: String) -> Bool {
        let t = normalise(text)
        return t.contains("platform") || t.contains("macos") || t.range(of: "\\bios\\b", options: .regularExpression) != nil
    }

    static func deniesAccess(_ text: String) -> Bool {
        let t = normalise(text)
        if t.trimmingCharacters(in: .whitespaces).isEmpty || t.contains("<html") || mentionsPlatform(t) || t.contains("invalid access token") {
            return false
        }
        return accessPhrases.contains { t.contains($0) }
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}
