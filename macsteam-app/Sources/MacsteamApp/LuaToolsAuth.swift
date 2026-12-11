import AppKit
import CryptoKit
import Foundation
import Security

// Sign-in to lua.tools, ported from LuaTools' AuthService.cs (MIT, see THIRD_PARTY_NOTICES.md).
// lua.tools accounts live in a Supabase project at db.lua.tools. A session is a short-lived access
// token (sent as `Authorization: Bearer` to lua.tools APIs) plus a refresh token that renews it.
//
// Tokens, codes and PKCE verifiers are never logged, printed or put in error messages.

enum LuaToolsAuthConfig {
    static let supabaseURL = "https://db.lua.tools"
    /// Supabase anon key from AppConfig.cs. It's a public client value that also ships in the
    /// lua.tools web bundle; it identifies the project, it doesn't authorize anything by itself.
    static let supabaseAnonKey =
        "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpYXQiOjE3NzYwMzkzNzYsImV4cCI6MTg5MzQ1NjAwMCwicm9sZSI6ImFub24iLCJpc3MiOiJzdXBhYmFzZSJ9.f_-K38u3odjltP-g_67FVmG32Vg-_-k-lNBvIaVUVBM"
    static let apiBaseURL = "https://lua.tools"
    /// Registered in the lua.tools Supabase redirect allow-list, so the port and path are fixed.
    static let callbackPort: UInt16 = 53789
    static let callbackPath = "/callback"
    static let callbackURL = "http://localhost:53789/callback"
    /// Accounts created by the Discord bot's /login placeholder flow use this email domain.
    static let botAccountEmailDomain = "@bot.lua.tools"
    static let keychainService = "com.macsteam.app.luatools"
}

enum LuaToolsAuthError: LocalizedError, Equatable {
    case notSignedIn
    case sessionExpired
    case signInInProgress
    case callbackPortInUse(UInt16)
    case callbackServerFailed
    case browserOpenFailed
    case timedOut
    case denied(String)
    case codeEmpty
    case codeInvalid
    case codeExpired
    case server(Int)
    case invalidResponse
    case network(String)

    var errorDescription: String? {
        switch self {
        case .notSignedIn:
            "You're not signed in to LuaTools."
        case .sessionExpired:
            "Your LuaTools session has expired. Sign in again."
        case .signInInProgress:
            "A LuaTools sign-in is already in progress."
        case .callbackPortInUse(let port):
            "Port \(port) is in use by another app, so the browser can't return to macSteam+. " +
                "Quit the other app (or another macSteam+ or LuaTools window) and try again."
        case .callbackServerFailed:
            "Couldn't start the local sign-in listener."
        case .browserOpenFailed:
            "Couldn't open the sign-in page in your browser."
        case .timedOut:
            "Sign-in timed out. Try again and finish signing in within 5 minutes."
        case .denied(let reason):
            "Sign-in was cancelled or denied: \(reason)"
        case .codeEmpty:
            "Enter the code from the LuaTools Discord bot's /login command."
        case .codeInvalid:
            "That login code isn't valid. Run /login in the LuaTools Discord again to get a new one."
        case .codeExpired:
            "That login code has expired. Run /login in the LuaTools Discord again to get a new one."
        case .server(let status):
            "LuaTools sign-in failed (HTTP \(status)). Try again later."
        case .invalidResponse:
            "LuaTools returned an unexpected response."
        case .network(let message):
            "Couldn't reach LuaTools: \(message)"
        }
    }

    /// The server rejected the credentials themselves (as opposed to being down or unreachable).
    var isAuthRejection: Bool {
        if case .server(let status) = self { return status == 400 || status == 401 || status == 403 }
        return false
    }
}

// MARK: - Injection points

/// The HTTP layer, so tests can run without a network.
protocol LuaToolsAuthTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

struct URLSessionAuthTransport: LuaToolsAuthTransport {
    /// Ephemeral: no cookies, cache or credential storage for auth traffic.
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration)
    }()

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw LuaToolsAuthError.invalidResponse }
        return (data, http)
    }
}

/// Everything needed to restore a session at launch.
struct StoredLuaToolsSession: Codable, Equatable, Sendable, CustomStringConvertible {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    var displayName: String?
    var email: String?
    var avatarURL: String?

    var description: String { "StoredLuaToolsSession(expiresAt: \(expiresAt), tokens: <redacted>)" }
}

protocol LuaToolsSessionStore: Sendable {
    /// nil when nothing is saved. Throws when saved data exists but can't be read (for example the
    /// user denied keychain access).
    func load() throws -> StoredLuaToolsSession?
    func save(_ session: StoredLuaToolsSession) throws
    func clear() throws
}

struct KeychainSessionStore: LuaToolsSessionStore {
    let keychain = KeychainStore(service: LuaToolsAuthConfig.keychainService, account: "session")

    func load() throws -> StoredLuaToolsSession? {
        guard let data = try keychain.read() else { return nil }
        guard let session = try? Self.decoder.decode(StoredLuaToolsSession.self, from: data) else {
            try? keychain.delete() // unreadable leftovers: drop them
            return nil
        }
        return session
    }

    func save(_ session: StoredLuaToolsSession) throws {
        try keychain.write(try Self.encoder.encode(session))
    }

    func clear() throws {
        try keychain.delete()
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()
}

// MARK: - PKCE

enum PKCE {
    /// 48 random bytes, base64url: a 64-character verifier, as AuthService.cs makes it.
    static func makeVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 48)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
        return base64URL(Data(bytes))
    }

    /// RFC 7636 S256: BASE64URL(SHA256(ASCII(verifier))).
    static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

// MARK: - Service

@MainActor
final class LuaToolsAuth {
    static let shared = LuaToolsAuth()

    /// Posted on the main thread when sign-in state or the account's display info changes.
    static let didChangeNotification = Notification.Name("LuaToolsAuthDidChange")

    /// Refresh when the access token has less than this left.
    nonisolated static let refreshMargin: TimeInterval = 120
    nonisolated static let callbackTimeout: TimeInterval = 300

    private let transport: any LuaToolsAuthTransport
    private let store: any LuaToolsSessionStore
    private let now: @Sendable () -> Date
    private let openURL: @MainActor (URL) -> Bool
    private let callbackPort: UInt16
    private let callbackTimeout: TimeInterval

    private var session: StoredLuaToolsSession?
    private var restored = false
    /// Bumped whenever the session is replaced or cleared, so a refresh that finishes afterwards
    /// can't resurrect or overwrite it.
    private var generation = 0
    private var refreshTask: Task<String, Error>?
    private var discordSignInRunning = false

    init(transport: any LuaToolsAuthTransport = URLSessionAuthTransport(),
         store: any LuaToolsSessionStore = KeychainSessionStore(),
         now: @escaping @Sendable () -> Date = { Date() },
         openURL: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) },
         callbackPort: UInt16 = LuaToolsAuthConfig.callbackPort,
         callbackTimeout: TimeInterval = LuaToolsAuth.callbackTimeout) {
        self.transport = transport
        self.store = store
        self.now = now
        self.openURL = openURL
        self.callbackPort = callbackPort
        self.callbackTimeout = callbackTimeout
    }

    // MARK: State for the UI

    var isSignedIn: Bool {
        restoreIfNeeded()
        return session != nil
    }

    /// Discord global name, else full name, else email (same order as AuthService.cs).
    var displayName: String? {
        restoreIfNeeded()
        return session?.displayName
    }

    var email: String? {
        restoreIfNeeded()
        return session?.email
    }

    var avatarURL: URL? {
        restoreIfNeeded()
        return session?.avatarURL.flatMap(URL.init(string:))
    }

    /// Signed in with a Discord-bot placeholder account rather than a full lua.tools account.
    var isBotProvisioned: Bool {
        restoreIfNeeded()
        return session?.email?.lowercased().hasSuffix(LuaToolsAuthConfig.botAccountEmailDomain) == true
    }

    /// True while `signInWithDiscord()` is waiting for the browser.
    var isSigningIn: Bool { discordSignInRunning }

    // MARK: Sign-in

    /// Discord OAuth through Supabase with PKCE (S256). Opens the default browser and waits up to
    /// 5 minutes for the redirect on http://localhost:53789/callback. Cancel the calling task to stop.
    func signInWithDiscord() async throws {
        guard !discordSignInRunning else { throw LuaToolsAuthError.signInInProgress }
        discordSignInRunning = true
        defer { discordSignInRunning = false }

        let verifier = PKCE.makeVerifier()
        let challenge = PKCE.challenge(for: verifier)

        let server = LoopbackCallbackServer(port: callbackPort, path: LuaToolsAuthConfig.callbackPath)
        do {
            try await server.start()
        } catch LoopbackCallbackServer.ServerError.portInUse(let port) {
            throw LuaToolsAuthError.callbackPortInUse(port)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw LuaToolsAuthError.callbackServerFailed
        }
        defer { server.stop() }

        try Task.checkCancellation()
        guard openURL(Self.authorizeURL(challenge: challenge)) else {
            throw LuaToolsAuthError.browserOpenFailed
        }

        let outcome: LoopbackCallbackServer.Outcome
        do {
            outcome = try await server.waitForCallback(timeout: callbackTimeout)
        } catch LoopbackCallbackServer.ServerError.timedOut {
            throw LuaToolsAuthError.timedOut
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw LuaToolsAuthError.callbackServerFailed
        }

        let code: String
        switch outcome {
        case .error(let reason): throw LuaToolsAuthError.denied(reason)
        case .code(let value): code = value
        }
        try Task.checkCancellation()

        let request = Self.supabaseRequest(path: "/auth/v1/token?grant_type=pkce",
                                           body: ["auth_code": code, "code_verifier": verifier])
        let response = try await sendForSession(request)
        apply(response, replacingSession: true)
    }

    /// The Discord bot `/login` flow: redeem the 6-character code for a magic-link token hash, then
    /// verify that into a session. Codes are single-use and expire after 5 minutes.
    func signIn(code: String) async throws {
        let normalized = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !normalized.isEmpty else { throw LuaToolsAuthError.codeEmpty }

        // Step 1: redeem. The code itself is the credential, so no apikey header (as in AuthService.cs).
        var redeem = URLRequest(url: URL(string: LuaToolsAuthConfig.apiBaseURL + "/api/auth/code/redeem")!)
        redeem.httpMethod = "POST"
        redeem.setValue("application/json", forHTTPHeaderField: "Content-Type")
        redeem.httpBody = try JSONSerialization.data(withJSONObject: ["code": normalized])

        let (data, response) = try await send(redeem)
        switch response.statusCode {
        case 200..<300: break
        case 410: throw LuaToolsAuthError.codeExpired
        case 400, 404: throw LuaToolsAuthError.codeInvalid
        default: throw LuaToolsAuthError.server(response.statusCode)
        }
        guard let redeemed = try? JSONDecoder().decode(CodeRedeemResponse.self, from: data),
              let tokenHash = redeemed.token, !tokenHash.isEmpty
        else { throw LuaToolsAuthError.invalidResponse }

        // Step 2: verify the magic-link token hash into an access/refresh session.
        let verify = Self.supabaseRequest(path: "/auth/v1/verify",
                                          body: ["type": "magiclink", "token_hash": tokenHash])
        let session = try await sendForSession(verify)
        apply(session, replacingSession: true)
    }

    // MARK: Tokens

    /// A usable access token, refreshed first when it has less than 2 minutes left. Concurrent
    /// callers share one refresh. Throws `notSignedIn`, or `sessionExpired` when the server rejects
    /// the refresh token (the service is then signed out).
    func validAccessToken() async throws -> String {
        restoreIfNeeded()
        guard let session else { throw LuaToolsAuthError.notSignedIn }
        if session.expiresAt > now().addingTimeInterval(Self.refreshMargin) {
            return session.accessToken
        }
        return try await refresh()
    }

    /// Clears the session from memory and the keychain. AuthService.cs signs out locally only (no
    /// server logout call), and this does the same.
    func signOut() {
        restored = true
        let hadSession = session != nil
        clearSession()
        if hadSession { postChange() }
    }

    // MARK: Internals

    private func refresh() async throws -> String {
        if let refreshTask { return try await refreshTask.value }
        guard let refreshToken = session?.refreshToken else { throw LuaToolsAuthError.notSignedIn }
        let started = generation

        let task = Task<String, Error> { @MainActor in
            defer { if self.generation == started { self.refreshTask = nil } }
            do {
                let request = Self.supabaseRequest(path: "/auth/v1/token?grant_type=refresh_token",
                                                   body: ["refresh_token": refreshToken])
                let response = try await self.sendForSession(request)
                guard self.generation == started else { throw LuaToolsAuthError.notSignedIn }
                self.apply(response, replacingSession: false)
                return response.accessToken
            } catch let error as LuaToolsAuthError where error.isAuthRejection {
                if self.generation == started {
                    self.clearSession()
                    self.postChange()
                }
                throw LuaToolsAuthError.sessionExpired
            }
        }
        refreshTask = task
        return try await task.value
    }

    private func restoreIfNeeded() {
        guard !restored else { return }
        restored = true
        // Keychain denial or a locked keychain: stay signed out for this run but keep the item.
        session = try? store.load()
    }

    private func apply(_ response: SessionResponse, replacingSession: Bool) {
        restored = true
        if replacingSession {
            generation += 1
            refreshTask = nil
        }
        let previous = session
        var next = StoredLuaToolsSession(
            accessToken: response.accessToken,
            refreshToken: response.refreshToken,
            expiresAt: now().addingTimeInterval(response.expiresIn),
            displayName: replacingSession ? nil : previous?.displayName,
            email: replacingSession ? nil : previous?.email,
            avatarURL: replacingSession ? nil : previous?.avatarURL)
        if let user = response.user {
            let meta = user.userMetadata
            next.displayName = meta?.customClaims?.globalName ?? meta?.fullName ?? meta?.name ?? user.email
            next.email = user.email
            next.avatarURL = meta?.avatarURL
        }
        session = next
        // A failed save must not break sign-in: the session is live in memory either way.
        try? store.save(next)

        if replacingSession || previous?.displayName != next.displayName || previous?.email != next.email
            || previous?.avatarURL != next.avatarURL {
            postChange()
        }
    }

    private func clearSession() {
        generation += 1
        refreshTask = nil
        session = nil
        try? store.clear()
    }

    private func postChange() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            return try await transport.send(request)
        } catch let error as LuaToolsAuthError {
            throw error
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError {
            throw LuaToolsAuthError.network(error.localizedDescription)
        } catch {
            throw LuaToolsAuthError.network("The request failed.")
        }
    }

    private func sendForSession(_ request: URLRequest) async throws -> SessionResponse {
        let (data, response) = try await send(request)
        guard (200..<300).contains(response.statusCode) else {
            throw LuaToolsAuthError.server(response.statusCode)
        }
        guard let session = try? JSONDecoder().decode(SessionResponse.self, from: data),
              !session.accessToken.isEmpty, !session.refreshToken.isEmpty
        else { throw LuaToolsAuthError.invalidResponse }
        return session
    }

    nonisolated static func authorizeURL(challenge: String) -> URL {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let redirect = LuaToolsAuthConfig.callbackURL.addingPercentEncoding(withAllowedCharacters: allowed)!
        return URL(string: LuaToolsAuthConfig.supabaseURL + "/auth/v1/authorize?provider=discord" +
            "&redirect_to=\(redirect)" +
            "&code_challenge=\(challenge)&code_challenge_method=s256")!
    }

    nonisolated static func supabaseRequest(path: String, body: [String: String]) -> URLRequest {
        var request = URLRequest(url: URL(string: LuaToolsAuthConfig.supabaseURL + path)!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(LuaToolsAuthConfig.supabaseAnonKey, forHTTPHeaderField: "apikey")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }
}

// MARK: - Wire formats (ApiModels.cs)

/// Response from /api/auth/code/redeem.
private struct CodeRedeemResponse: Decodable {
    let token: String?
}

/// Supabase /auth/v1/token and /auth/v1/verify response.
struct SessionResponse: Decodable, Sendable, CustomStringConvertible {
    let accessToken: String
    let refreshToken: String
    let expiresIn: TimeInterval
    let user: User?

    struct User: Decodable, Sendable {
        let email: String?
        let userMetadata: Metadata?

        enum CodingKeys: String, CodingKey {
            case email
            case userMetadata = "user_metadata"
        }
    }

    struct Metadata: Decodable, Sendable {
        let fullName: String?
        let name: String?
        let avatarURL: String?
        let customClaims: CustomClaims?

        enum CodingKeys: String, CodingKey {
            case fullName = "full_name"
            case name
            case avatarURL = "avatar_url"
            case customClaims = "custom_claims"
        }
    }

    struct CustomClaims: Decodable, Sendable {
        let globalName: String?

        enum CodingKeys: String, CodingKey {
            case globalName = "global_name"
        }
    }

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case user
    }

    var description: String { "SessionResponse(expiresIn: \(expiresIn), tokens: <redacted>)" }
}
