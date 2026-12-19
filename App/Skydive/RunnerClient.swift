import Foundation
import Security

/// Talks to the XCTest runner, which sees the screen and touches it for the app.
/// A runner started from a Mac launches the app with its port and token, and the app keeps them for later
/// launches. A runner the app starts itself gets the app's token.
final class RunnerClient: Sendable {
    struct Info {
        let width: Double
        let height: Double
        /// Whether the app started the runner itself.
        var own = false
    }

    struct Frame {
        let pixels: Data
        let width: Int
        let height: Int
        let stride: Int
        let captureNs: Int64
    }

    enum Failure: LocalizedError {
        case unreachable
        case unauthorized
        case rejected(String)

        var errorDescription: String? {
            switch self {
            case .unreachable: return "The control runner isn't running"
            case .unauthorized: return "The control runner was started for another install"
            case .rejected(let why): return why
            }
        }
    }

    private static let portKey = "runnerPort"
    private static let tokenKey = "runnerToken"

    let port: Int
    private let token: String
    private let http: URLSession

    init(port: Int, token: String) {
        self.port = port
        self.token = token
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.httpMaximumConnectionsPerHost = 4
        config.connectionProxyDictionary = [:]
        http = URLSession(configuration: config)
    }

    /// Keeps the port and token the runner passed when it launched the app.
    static func adoptLaunchEnvironment() {
        let env = ProcessInfo.processInfo.environment
        guard let token = env["SKYDIVE_RUNNER_TOKEN"], !token.isEmpty else { return }
        UserDefaults.standard.set(token, forKey: tokenKey)
        UserDefaults.standard.set(Int(env["SKYDIVE_RUNNER_PORT"] ?? "") ?? 6643, forKey: portKey)
    }

    static func configured(_ defaults: UserDefaults = .standard) -> RunnerClient? {
        guard let token = defaults.string(forKey: tokenKey) else { return nil }
        let port = defaults.integer(forKey: portKey)
        return RunnerClient(port: port > 0 ? port : 6643, token: token)
    }

    /// The client for a runner the app starts itself: the token is made here the first time.
    static func own(_ defaults: UserDefaults = .standard) -> RunnerClient {
        if let client = configured(defaults) { return client }
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let token = bytes.map { String(format: "%02x", $0) }.joined()
        defaults.set(token, forKey: tokenKey)
        return RunnerClient(port: 6643, token: token)
    }

    /// What the runner needs to be started with so that this client reaches it.
    var environment: String { "SKYDIVE_RUNNER_TOKEN=\(token)\nSKYDIVE_RUNNER_PORT=\(port)" }

    func info() async throws -> Info {
        let (data, _) = try await call("GET", "/info")
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? JSON,
              let w = Json.number(o["width"]), let h = Json.number(o["height"]), w > 0, h > 0 else {
            throw Failure.rejected("The control runner sent an unreadable answer")
        }
        return Info(width: w, height: h, own: o["own"] as? Bool ?? false)
    }

    /// Ends a runner the app started itself, which takes "Automation Running" off the screen.
    func stop() async throws {
        _ = try await call("POST", "/stop")
    }

    /// The current screen, scaled to the picture size, as BGRA rows.
    func frame() async throws -> Frame {
        let (data, response) = try await call("GET", "/frame")
        func header(_ name: String) -> Int64? { (response.value(forHTTPHeaderField: name)).flatMap { Int64($0) } }
        guard let w = header("X-Width"), let h = header("X-Height"), let stride = header("X-Stride"),
              let at = header("X-Capture-Ns"), w > 0, h > 0, Int64(data.count) >= stride * h else {
            throw Failure.rejected("The control runner sent an unreadable frame")
        }
        return Frame(pixels: data, width: Int(w), height: Int(h), stride: Int(stride), captureNs: at)
    }

    /// One touch: down at the first point, through the rest, up at the last. Points are [x, y, seconds].
    func path(_ points: [[Double]]) async throws {
        let seconds = points.last?.last ?? 0
        _ = try await call("POST", "/path", ["points": points], timeout: 15 + seconds)
    }

    func type(_ text: String) async throws {
        _ = try await call("POST", "/type", ["text": text], timeout: 15 + Double(text.count) / 20)
    }

    func key(_ name: String, modifiers: [String]) async throws {
        _ = try await call("POST", "/key", ["key": name, "modifiers": modifiers])
    }

    func home() async throws {
        _ = try await call("POST", "/home")
    }

    private func call(_ method: String, _ path: String, _ body: JSON? = nil, timeout: Double = 15) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await http.data(for: request)
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw Failure.unreachable
        }
        guard let http = response as? HTTPURLResponse else { throw Failure.unreachable }
        switch http.statusCode {
        case 200..<300: return (data, http)
        case 401: throw Failure.unauthorized
        default: throw Failure.rejected(String(decoding: data.prefix(300), as: UTF8.self))
        }
    }
}
