import AuthenticationServices
import CryptoKit
import Foundation
import Security
import UIKit

/// "Sign in with ChatGPT": OAuth authorization code with PKCE, received on a one-shot loopback listener.
/// Tokens are kept in the Keychain, on this device only.
@MainActor
final class ChatGptAccount: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = ChatGptAccount()

    private static let issuer = "https://auth.openai.com"
    private static let clientId = "app_EMoamEEZ73f0CkXaXp7hrann"
    private static let port: UInt16 = 1455
    private static let redirect = "http://127.0.0.1:1455/auth/callback"
    private static let scope = "openid profile email offline_access"
    private static let returnScheme = "com.mobilerun.skydive"
    private static let keychainService = "com.mobilerun.skydive.chatgpt"
    private static let unreachable = "Could not reach ChatGPT"
    private static let listenMs: Int64 = 180_000

    struct Tokens: Codable {
        let access: String
        let refresh: String
        let idToken: String
        let expiresAt: Date
        let accountId: String?
        let email: String?
    }

    struct SignInError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private var cached: Tokens?
    // Bumped on sign-out: token work that started before it must not store its result.
    private var signOuts = 0
    private var attempt: Attempt?
    private var refreshing: Task<Tokens, Error>?

    var signedIn: Bool { load() != nil }
    var email: String? { load()?.email }

    // MARK: - Sign-in

    /// Touched only on the main thread.
    private final class Attempt: @unchecked Sendable {
        let state: String
        var server: LoopbackHTTPServer?
        var browser: ASWebAuthenticationSession?
        var timeout: (() -> Void)?
        private var continuation: CheckedContinuation<String, Error>?

        init(state: String, continuation: CheckedContinuation<String, Error>) {
            self.state = state
            self.continuation = continuation
        }

        var open: Bool { continuation != nil }

        func finish(_ result: Result<String, Error>) {
            guard let c = continuation else { return }
            continuation = nil
            timeout?()
            server?.stop()
            server = nil
            c.resume(with: result)
        }
    }

    /// Opens the ChatGPT sign-in page and returns once the code has been exchanged for tokens.
    func signIn() async throws -> Tokens {
        cancelSignIn()
        let verifier = Self.randomToken(32)
        let challenge = Self.base64Url(Data(SHA256.hash(data: Data(verifier.utf8))))
        let state = Self.randomToken(32)
        var url = URLComponents(string: "\(Self.issuer)/oauth/authorize")!
        url.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: Self.clientId),
            URLQueryItem(name: "redirect_uri", value: Self.redirect),
            URLQueryItem(name: "scope", value: Self.scope),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "id_token_add_organizations", value: "true"),
            URLQueryItem(name: "codex_cli_simplified_flow", value: "true"),
            URLQueryItem(name: "state", value: state),
        ]
        let authorize = url.url!
        let startedAt = signOuts
        let code = try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, Error>) in
            let a = Attempt(state: state, continuation: c)
            attempt = a
            listen(a, authorize)
        }
        let tokens = try await exchangeWithRetry(code, verifier)
        if signOuts != startedAt { throw CancellationError() }
        save(tokens)
        return tokens
    }

    func cancelSignIn() {
        guard let a = attempt else { return }
        attempt = nil
        a.browser?.cancel()
        a.finish(.failure(CancellationError()))
    }

    private func listen(_ a: Attempt, _ authorize: URL) {
        let server: LoopbackHTTPServer
        do {
            server = try LoopbackHTTPServer(port: Self.port) { @Sendable [weak self, weak a] request, reply in
                onMain {
                    guard let self, let a else { return reply(.text(404, "Not found")) }
                    self.callback(a, request, reply)
                }
            }
        } catch {
            return a.finish(.failure(SignInError(message: "Couldn't start sign-in")))
        }
        a.server = server
        server.start { @Sendable [weak self, weak a] error in
            onMain {
                guard let self, let a, a.open else { return }
                if error != nil { return a.finish(.failure(SignInError(message: "Port 1455 is busy, try again shortly"))) }
                self.openBrowser(a, authorize)
            }
        }
        a.timeout = onMain(after: Self.listenMs) { [weak a] in
            a?.browser?.cancel()
            a?.finish(.failure(SignInError(message: "Sign-in timed out")))
        }
    }

    private func openBrowser(_ a: Attempt, _ authorize: URL) {
        let browser = ASWebAuthenticationSession(url: authorize, callbackURLScheme: Self.returnScheme) { @Sendable [weak a] _, error in
            onMain {
                // The loopback listener already has the code when the page sends the browser back here.
                guard let a, a.open else { return }
                let cancelled = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
                a.finish(.failure(cancelled ? CancellationError() : SignInError(message: "Sign-in was cancelled")))
            }
        }
        browser.presentationContextProvider = self
        a.browser = browser
        if !browser.start() { a.finish(.failure(SignInError(message: "Couldn't open the sign-in page"))) }
    }

    private func callback(_ a: Attempt, _ request: HTTPRequest, _ reply: (HTTPResponse) -> Void) {
        guard request.path == "/auth/callback", request.query["state"] == a.state, a.open else {
            return reply(.text(404, "Not found"))
        }
        let code = request.query["code"].flatMap { $0.isEmpty ? nil : $0 }
        reply(Self.page(code != nil ? "Signed in" : "Sign-in failed",
                        code != nil ? "You can return to iOS Portal." : "Return to iOS Portal and try again."))
        a.finish(code.map { .success($0) } ?? .failure(SignInError(message: "Sign-in was cancelled")))
        // The page sends the browser back to the app; close it ourselves if it doesn't.
        onMain(after: 1_500) { [weak a] in a?.browser?.cancel() }
    }

    private static func page(_ title: String, _ line: String) -> HTTPResponse {
        let back = "\(returnScheme)://signed-in"
        let html = "<!doctype html><meta name=viewport content='width=device-width,initial-scale=1'><title>\(title)</title>" +
            "<body style='font-family:-apple-system,sans-serif;text-align:center;padding:48px 24px'><h2>\(title)</h2><p>\(line)</p>" +
            "<p><a href=\"\(back)\">Open iOS Portal</a></p><script>location.href='\(back)'</script></body>"
        return HTTPResponse(status: 200, headers: ["Content-Type": "text/html; charset=utf-8", "Referrer-Policy": "no-referrer"],
                            body: Data(html.utf8))
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated { keyWindow() }
    }

    private func keyWindow() -> ASPresentationAnchor {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        return windows.first(where: \.isKeyWindow) ?? windows.first ?? ASPresentationAnchor()
    }

    /// The browser may still be in front, where network can be held back briefly.
    private func exchangeWithRetry(_ code: String, _ verifier: String) async throws -> Tokens {
        var tries = 0
        while true {
            do {
                return try await tokenRequest([
                    "grant_type": "authorization_code",
                    "code": code,
                    "redirect_uri": Self.redirect,
                    "client_id": Self.clientId,
                    "code_verifier": verifier,
                ], previous: nil)
            } catch let e as SignInError where e.message == Self.unreachable {
                tries += 1
                if tries > 2 { throw e }
                try await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
    }

    // MARK: - Tokens

    /// A valid access token, refreshed when it is about to expire.
    func accessToken(force: Bool = false) async throws -> Tokens {
        if let running = refreshing { return try await running.value }
        guard let current = load() else { throw SignInError(message: "Sign in with ChatGPT first") }
        if !force && current.expiresAt.timeIntervalSinceNow > 60 { return current }
        let startedAt = signOuts
        let task = Task { () throws -> Tokens in
            try await self.tokenRequest([
                "grant_type": "refresh_token",
                "refresh_token": current.refresh,
                "client_id": Self.clientId,
            ], previous: current)
        }
        refreshing = task
        defer { refreshing = nil }
        let refreshed = try await task.value
        if signOuts != startedAt { throw SignInError(message: "Signed out") }
        save(refreshed)
        return refreshed
    }

    func signOut() {
        signOuts += 1
        cached = nil
        SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: Self.keychainService] as CFDictionary)
    }

    private func tokenRequest(_ form: [String: String], previous: Tokens?) async throws -> Tokens {
        var request = URLRequest(url: URL(string: "\(Self.issuer)/oauth/token")!, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        request.httpBody = Data(form.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
        }.joined(separator: "&").utf8)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw SignInError(message: Self.unreachable)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            if status == 400 || status == 401 { throw SignInError(message: "Signed out by ChatGPT, sign in again") }
            throw SignInError(message: "ChatGPT sign-in failed (HTTP \(status))")
        }
        guard let body = (try? JSONSerialization.jsonObject(with: data)) as? JSON,
              let access = body["access_token"] as? String else { throw SignInError(message: "ChatGPT sign-in failed") }
        let idToken = (body["id_token"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? previous?.idToken ?? ""
        let claims = Self.jwtClaims(idToken)
        let auth = claims?.obj("https://api.openai.com/auth")
        guard let refresh = (body["refresh_token"] as? String).flatMap({ $0.isEmpty ? nil : $0 }) ?? previous?.refresh else {
            throw SignInError(message: "No refresh token")
        }
        let expiresIn = Json.number(body["expires_in"]) ?? 3600
        return Tokens(
            access: access,
            refresh: refresh,
            idToken: idToken,
            expiresAt: Date().addingTimeInterval(expiresIn),
            accountId: auth?.str("chatgpt_account_id").nilIfEmpty ?? previous?.accountId,
            email: claims?.str("email").nilIfEmpty ?? previous?.email
        )
    }

    private static func jwtClaims(_ jwt: String) -> JSON? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var b64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? JSON
    }

    // MARK: - Storage

    private func save(_ tokens: Tokens) {
        guard let data = try? JSONEncoder().encode(tokens) else { return }
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: Self.keychainService, kSecAttrAccount: "tokens"]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData] = data
        add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
        cached = tokens
    }

    private func load() -> Tokens? {
        if let cached { return cached }
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: Self.keychainService, kSecAttrAccount: "tokens",
            kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        guard let tokens = try? JSONDecoder().decode(Tokens.self, from: data) else {
            signOut()
            return nil
        }
        cached = tokens
        return tokens
    }

    private static func randomToken(_ bytes: Int) -> String {
        var data = Data(count: bytes)
        _ = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, bytes, $0.baseAddress!) }
        return base64Url(data)
    }

    private static func base64Url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
