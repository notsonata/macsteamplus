import CryptoKit
import Foundation
import XCTest
@testable import MacsteamApp

// MARK: - Fakes

final class FakeTransport: LuaToolsAuthTransport, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) async throws -> (Int, Data)
    private let lock = NSLock()
    private var _requests: [URLRequest] = []
    private let handler: Handler

    init(handler: @escaping Handler) { self.handler = handler }

    var requests: [URLRequest] { lock.withLock { _requests } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { _requests.append(request) }
        let (status, data) = try await handler(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (data, response)
    }
}

final class MemoryStore: LuaToolsSessionStore, @unchecked Sendable {
    private let lock = NSLock()
    private var value: StoredLuaToolsSession?
    init(_ value: StoredLuaToolsSession? = nil) { self.value = value }
    var current: StoredLuaToolsSession? { lock.withLock { value } }
    func load() throws -> StoredLuaToolsSession? { lock.withLock { value } }
    func save(_ session: StoredLuaToolsSession) throws { lock.withLock { value = session } }
    func clear() throws { lock.withLock { value = nil } }
}

final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var _now = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { lock.withLock { _now } }
    func advance(_ seconds: TimeInterval) { lock.withLock { _now += seconds } }
}

func sessionJSON(access: String, refresh: String, expiresIn: Int = 3600, email: String? = "user@example.com",
                 globalName: String? = "Tester") -> Data {
    var user: [String: Any] = ["id": "u1"]
    if let email { user["email"] = email }
    if let globalName { user["user_metadata"] = ["custom_claims": ["global_name": globalName], "full_name": "Full"] }
    return try! JSONSerialization.data(withJSONObject: [
        "access_token": access, "refresh_token": refresh, "expires_in": expiresIn,
        "token_type": "bearer", "user": user,
    ])
}

func body(of request: URLRequest) -> [String: String] {
    (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: String] ?? [:]
}

// MARK: - PKCE

final class PKCETests: XCTestCase {
    func testRFC7636AppendixBVector() {
        XCTAssertEqual(PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
                       "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    func testVerifierShape() {
        let verifier = PKCE.makeVerifier()
        XCTAssertEqual(verifier.count, 64)
        XCTAssertNil(verifier.rangeOfCharacter(from: CharacterSet(charactersIn: "+/=")))
        XCTAssertNotEqual(verifier, PKCE.makeVerifier())
    }

    func testAuthorizeURL() {
        let url = LuaToolsAuth.authorizeURL(challenge: "abc-_123").absoluteString
        XCTAssertEqual(url, "https://db.lua.tools/auth/v1/authorize?provider=discord" +
            "&redirect_to=http%3A%2F%2Flocalhost%3A53789%2Fcallback" +
            "&code_challenge=abc-_123&code_challenge_method=s256")
    }
}

// MARK: - Loopback listener

final class LoopbackParsingTests: XCTestCase {
    func parse(_ line: String) -> LoopbackCallbackServer.ParsedRequest {
        LoopbackCallbackServer.parse(head: line + "\r\nHost: localhost:53789", expectedPath: "/callback")
    }

    func testParsing() {
        XCTAssertEqual(parse("GET /callback?code=abc HTTP/1.1"), .callback(.code("abc")))
        XCTAssertEqual(parse("GET /callback?error=access_denied&error_description=The+user+denied HTTP/1.1"),
                       .callback(.error("The user denied")))
        XCTAssertEqual(parse("GET /callback?error=access_denied HTTP/1.1"), .callback(.error("access_denied")))
        XCTAssertEqual(parse("GET /callback HTTP/1.1"), .badRequest)
        XCTAssertEqual(parse("GET /callback?code= HTTP/1.1"), .badRequest)
        XCTAssertEqual(parse("GET /favicon.ico HTTP/1.1"), .notFound)
        XCTAssertEqual(parse("GET /callback/x?code=abc HTTP/1.1"), .notFound)
        XCTAssertEqual(parse("POST /callback?code=abc HTTP/1.1"), .methodNotAllowed)
        XCTAssertEqual(parse("garbage"), .badRequest)
    }
}

final class LoopbackServerTests: XCTestCase {
    /// Runs curl and returns (HTTP status, body). Status 0 means curl couldn't connect.
    func curl(_ url: String) throws -> (Int, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = ["-s", "--max-time", "5", "-w", "\n%{http_code}", url]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        return (Int(lines.last ?? "") ?? 0, lines.dropLast().joined(separator: "\n"))
    }

    func testCallbackOnRegisteredPort() async throws {
        let server = LoopbackCallbackServer(port: 53789)
        try await server.start()

        let wait = Task { try await server.waitForCallback(timeout: 20) }

        let (wrongStatus, _) = try curl("http://127.0.0.1:53789/other?code=nope")
        XCTAssertEqual(wrongStatus, 404)
        let (emptyStatus, _) = try curl("http://127.0.0.1:53789/callback")
        XCTAssertEqual(emptyStatus, 400)

        let (status, page) = try curl("http://127.0.0.1:53789/callback?code=test")
        XCTAssertEqual(status, 200)
        XCTAssertTrue(page.contains("You can close this tab"))

        let outcome = try await wait.value
        XCTAssertEqual(outcome, .code("test"))

        // Shut down after the first valid callback.
        try await Task.sleep(nanoseconds: 200_000_000)
        let (afterStatus, _) = try curl("http://127.0.0.1:53789/callback?code=second")
        XCTAssertEqual(afterStatus, 0)
    }

    func testPortInUse() async throws {
        let first = LoopbackCallbackServer(port: 53792)
        try await first.start()
        defer { first.stop() }
        do {
            try await LoopbackCallbackServer(port: 53792).start()
            XCTFail("second bind should fail")
        } catch let error as LoopbackCallbackServer.ServerError {
            XCTAssertEqual(error, .portInUse(53792))
        }
    }

    func testTimeoutAndCancel() async throws {
        let server = LoopbackCallbackServer(port: 53803)
        try await server.start()
        do {
            _ = try await server.waitForCallback(timeout: 0.2)
            XCTFail("expected timeout")
        } catch let error as LoopbackCallbackServer.ServerError {
            XCTAssertEqual(error, .timedOut)
        }

        let other = LoopbackCallbackServer(port: 53804)
        try await other.start()
        let task = Task { try await other.waitForCallback(timeout: 30) }
        try await Task.sleep(nanoseconds: 100_000_000)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }
}

// MARK: - Session and refresh

@MainActor
final class LuaToolsAuthTests: XCTestCase {
    var clock = FakeClock()

    func makeAuth(store: MemoryStore, transport: FakeTransport, port: UInt16 = 53795,
                  openURL: @escaping @MainActor (URL) -> Bool = { _ in true }) -> LuaToolsAuth {
        let clock = self.clock
        return LuaToolsAuth(transport: transport, store: store, now: { clock.now },
                            openURL: openURL, callbackPort: port, callbackTimeout: 10)
    }

    func stored(expiresIn: TimeInterval) -> StoredLuaToolsSession {
        StoredLuaToolsSession(accessToken: "old-access", refreshToken: "old-refresh",
                              expiresAt: clock.now + expiresIn, displayName: "Tester",
                              email: "user@example.com", avatarURL: nil)
    }

    func testNoRefreshWhenComfortablyValid() async throws {
        let transport = FakeTransport { _ in XCTFail("no request expected"); return (500, Data()) }
        let auth = makeAuth(store: MemoryStore(stored(expiresIn: 600)), transport: transport)
        XCTAssertTrue(auth.isSignedIn)
        let token = try await auth.validAccessToken()
        XCTAssertEqual(token, "old-access")
        XCTAssertEqual(transport.requests.count, 0)
    }

    func testRefreshWithinTwoMinutesIsSingleFlight() async throws {
        let transport = FakeTransport { _ in
            try await Task.sleep(nanoseconds: 200_000_000)
            return (200, sessionJSON(access: "new-access", refresh: "new-refresh"))
        }
        let store = MemoryStore(stored(expiresIn: 90))
        let auth = makeAuth(store: store, transport: transport)

        let callers = (0..<5).map { _ in Task { try await auth.validAccessToken() } }
        var tokens: [String] = []
        for caller in callers { tokens.append(try await caller.value) }
        XCTAssertEqual(tokens, Array(repeating: "new-access", count: 5))
        XCTAssertEqual(transport.requests.count, 1)

        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://db.lua.tools/auth/v1/token?grant_type=refresh_token")
        XCTAssertEqual(request.value(forHTTPHeaderField: "apikey"), LuaToolsAuthConfig.supabaseAnonKey)
        XCTAssertEqual(body(of: request), ["refresh_token": "old-refresh"])
        XCTAssertEqual(store.current?.refreshToken, "new-refresh")
        XCTAssertEqual(store.current?.expiresAt, clock.now + 3600)

        // Fresh now: no second refresh until the clock moves near expiry again.
        _ = try await auth.validAccessToken()
        XCTAssertEqual(transport.requests.count, 1)
        clock.advance(3600 - 100)
        _ = try await auth.validAccessToken()
        XCTAssertEqual(transport.requests.count, 2)
    }

    func testRejectedRefreshSignsOut() async throws {
        let transport = FakeTransport { _ in (400, Data(#"{"error":"invalid_grant"}"#.utf8)) }
        let store = MemoryStore(stored(expiresIn: -10))
        let auth = makeAuth(store: store, transport: transport)
        let changed = expectation(forNotification: LuaToolsAuth.didChangeNotification, object: auth)

        do {
            _ = try await auth.validAccessToken()
            XCTFail("expected sessionExpired")
        } catch let error as LuaToolsAuthError {
            XCTAssertEqual(error, .sessionExpired)
        }
        await fulfillment(of: [changed], timeout: 1)
        XCTAssertFalse(auth.isSignedIn)
        XCTAssertNil(store.current)
        do {
            _ = try await auth.validAccessToken()
            XCTFail("expected notSignedIn")
        } catch let error as LuaToolsAuthError {
            XCTAssertEqual(error, .notSignedIn)
        }
    }

    func testServerErrorDuringRefreshKeepsSession() async throws {
        let transport = FakeTransport { _ in (503, Data()) }
        let store = MemoryStore(stored(expiresIn: 30))
        let auth = makeAuth(store: store, transport: transport)
        do {
            _ = try await auth.validAccessToken()
            XCTFail("expected error")
        } catch let error as LuaToolsAuthError {
            XCTAssertEqual(error, .server(503))
        }
        XCTAssertTrue(auth.isSignedIn)
        XCTAssertNotNil(store.current)
    }

    func testSignOutClearsStore() {
        let store = MemoryStore(stored(expiresIn: 600))
        let auth = makeAuth(store: store, transport: FakeTransport { _ in (500, Data()) })
        XCTAssertTrue(auth.isSignedIn)
        auth.signOut()
        XCTAssertFalse(auth.isSignedIn)
        XCTAssertNil(store.current)
    }

    func testBotCodeSignIn() async throws {
        let transport = FakeTransport { request in
            switch request.url?.absoluteString {
            case "https://lua.tools/api/auth/code/redeem":
                return (200, Data(#"{"user_id":"u1","token":"hash123"}"#.utf8))
            case "https://db.lua.tools/auth/v1/verify":
                return (200, sessionJSON(access: "a1", refresh: "r1", email: "123@bot.lua.tools", globalName: nil))
            default:
                return (500, Data())
            }
        }
        let store = MemoryStore()
        let auth = makeAuth(store: store, transport: transport)
        XCTAssertFalse(auth.isSignedIn)

        try await auth.signIn(code: " ab12cd ")
        XCTAssertTrue(auth.isSignedIn)
        XCTAssertTrue(auth.isBotProvisioned)
        XCTAssertEqual(auth.displayName, "123@bot.lua.tools") // no metadata: falls back to email
        XCTAssertEqual(store.current?.refreshToken, "r1")

        let requests = transport.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(body(of: requests[0]), ["code": "AB12CD"])
        XCTAssertNil(requests[0].value(forHTTPHeaderField: "apikey"))
        XCTAssertEqual(body(of: requests[1]), ["type": "magiclink", "token_hash": "hash123"])
        XCTAssertEqual(requests[1].value(forHTTPHeaderField: "apikey"), LuaToolsAuthConfig.supabaseAnonKey)
    }

    func testBotCodeErrors() async {
        for (status, expected) in [(404, LuaToolsAuthError.codeInvalid), (400, .codeInvalid),
                                   (410, .codeExpired), (500, .server(500))] {
            let auth = makeAuth(store: MemoryStore(), transport: FakeTransport { _ in (status, Data()) })
            do {
                try await auth.signIn(code: "ZZZZZZ")
                XCTFail("expected error for \(status)")
            } catch let error as LuaToolsAuthError {
                XCTAssertEqual(error, expected)
                XCTAssertFalse(error.errorDescription!.contains("ZZZZZZ"))
            } catch {
                XCTFail("unexpected \(error)")
            }
        }
        let auth = makeAuth(store: MemoryStore(), transport: FakeTransport { _ in (200, Data()) })
        do {
            try await auth.signIn(code: "   ")
            XCTFail("expected codeEmpty")
        } catch {
            XCTAssertEqual(error as? LuaToolsAuthError, .codeEmpty)
        }
    }

    func testDiscordFlowEndToEndWithoutNetwork() async throws {
        let transport = FakeTransport { request in
            XCTAssertEqual(request.url?.absoluteString, "https://db.lua.tools/auth/v1/token?grant_type=pkce")
            return (200, sessionJSON(access: "a2", refresh: "r2"))
        }
        var openedURL: URL?
        let store = MemoryStore()
        let auth = makeAuth(store: store, transport: transport, port: 53796) { url in
            openedURL = url
            // Play the browser: hit the loopback redirect.
            Task.detached {
                var request = URLRequest(url: URL(string: "http://127.0.0.1:53796/callback?code=auth-code-1")!)
                request.timeoutInterval = 5
                _ = try? await URLSession.shared.data(for: request)
            }
            return true
        }

        try await auth.signInWithDiscord()
        XCTAssertTrue(auth.isSignedIn)
        XCTAssertEqual(auth.displayName, "Tester")
        XCTAssertFalse(auth.isBotProvisioned)

        let items = URLComponents(url: try XCTUnwrap(openedURL), resolvingAgainstBaseURL: false)?.queryItems ?? []
        let challenge = try XCTUnwrap(items.first { $0.name == "code_challenge" }?.value)
        let sent = body(of: try XCTUnwrap(transport.requests.first))
        XCTAssertEqual(sent["auth_code"], "auth-code-1")
        XCTAssertEqual(PKCE.challenge(for: try XCTUnwrap(sent["code_verifier"])), challenge)
    }

    func testDiscordFlowDeniedAndPortBusy() async throws {
        let denied = makeAuth(store: MemoryStore(), transport: FakeTransport { _ in (500, Data()) },
                              port: 53797) { _ in
            Task.detached {
                let url = URL(string: "http://127.0.0.1:53797/callback?error=access_denied&error_description=User+said+no")!
                _ = try? await URLSession.shared.data(from: url)
            }
            return true
        }
        do {
            try await denied.signInWithDiscord()
            XCTFail("expected denied")
        } catch {
            XCTAssertEqual(error as? LuaToolsAuthError, .denied("User said no"))
        }

        let blocker = LoopbackCallbackServer(port: 53798)
        try await blocker.start()
        defer { blocker.stop() }
        let busy = makeAuth(store: MemoryStore(), transport: FakeTransport { _ in (500, Data()) }, port: 53798)
        do {
            try await busy.signInWithDiscord()
            XCTFail("expected port in use")
        } catch {
            XCTAssertEqual(error as? LuaToolsAuthError, .callbackPortInUse(53798))
        }
    }

    func testDiscordFlowCancellation() async throws {
        let auth = makeAuth(store: MemoryStore(), transport: FakeTransport { _ in (500, Data()) }, port: 53799)
        let task = Task { try await auth.signInWithDiscord() }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertTrue(auth.isSigningIn)
        task.cancel()
        do {
            try await task.value
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertFalse(auth.isSigningIn)
    }
}

// MARK: - Keychain

final class KeychainStoreTests: XCTestCase {
    func testRoundTrip() throws {
        let store = KeychainStore(service: "com.macsteam.app.luatools.tests", account: UUID().uuidString)
        defer { try? store.delete() }
        XCTAssertNil(try store.read())
        try store.write(Data("one".utf8))
        XCTAssertEqual(try store.read(), Data("one".utf8))
        try store.write(Data("two".utf8))
        XCTAssertEqual(try store.read(), Data("two".utf8))
        try store.delete()
        XCTAssertNil(try store.read())
    }
}
