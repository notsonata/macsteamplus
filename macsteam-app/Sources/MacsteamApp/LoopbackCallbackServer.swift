import Foundation
import Network

/// A one-shot HTTP listener on 127.0.0.1 that receives an OAuth redirect.
///
/// It answers exactly one GET to `path` carrying `code`, or `error` / `error_description`, with a
/// small "you can close this tab" page, then shuts down. Other paths get a 404 and are otherwise
/// ignored, so a browser's favicon request can't end the flow.
final class LoopbackCallbackServer: @unchecked Sendable {
    enum Outcome: Sendable, Equatable {
        case code(String)
        case error(String)
    }

    enum ServerError: Error, Equatable {
        case portInUse(UInt16)
        case failed
        case timedOut
    }

    /// What one request asks for. Internal so tests can check parsing without sockets.
    enum ParsedRequest: Equatable {
        case callback(Outcome)
        case notFound
        case badRequest
        case methodNotAllowed
    }

    let port: UInt16
    let path: String

    private static let maxHeaderBytes = 16 * 1024

    // Everything below is only touched on `queue`, which is what makes the @unchecked Sendable safe.
    private let queue = DispatchQueue(label: "com.macsteam.app.loopback-callback")
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var readyContinuation: CheckedContinuation<Void, Error>?
    private var waiter: CheckedContinuation<Outcome, Error>?
    private var result: Result<Outcome, Error>?

    init(port: UInt16, path: String = "/callback") {
        self.port = port
        self.path = path
    }

    deinit {
        listener?.cancel()
        connections.values.forEach { $0.cancel() }
    }

    /// Binds 127.0.0.1:`port` and returns once the listener is accepting connections.
    func start() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { self.startOnQueue(continuation) }
        }
    }

    /// Waits for the first valid callback. Throws `ServerError.timedOut` after `timeout` seconds and
    /// `CancellationError` when the calling task is cancelled or `stop()` runs first.
    func waitForCallback(timeout: TimeInterval) async throws -> Outcome {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Outcome, Error>) in
                queue.async {
                    if let result = self.result {
                        continuation.resume(with: result)
                        return
                    }
                    self.waiter = continuation
                    self.queue.asyncAfter(deadline: .now() + timeout) {
                        self.finish(.failure(ServerError.timedOut))
                    }
                }
            }
        } onCancel: {
            self.queue.async { self.finish(.failure(CancellationError())) }
        }
    }

    /// Shuts the listener down. A pending `waitForCallback` throws `CancellationError`.
    func stop() {
        queue.async { self.finish(.failure(CancellationError())) }
    }

    // MARK: - Request parsing

    static func parse(head: String, expectedPath: String) -> ParsedRequest {
        guard let line = head.split(separator: "\r\n", maxSplits: 1, omittingEmptySubsequences: false).first
        else { return .badRequest }
        let parts = line.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count == 3, parts[2].hasPrefix("HTTP/") else { return .badRequest }
        guard parts[0] == "GET" else { return .methodNotAllowed }
        let target = String(parts[1])
        guard target.hasPrefix("/"), let components = URLComponents(string: "http://127.0.0.1" + target)
        else { return .badRequest }
        guard components.percentEncodedPath == expectedPath else { return .notFound }

        let items = components.queryItems ?? []
        func value(_ name: String) -> String? {
            guard let value = items.first(where: { $0.name == name })?.value, !value.isEmpty else { return nil }
            return value
        }
        if let code = value("code") { return .callback(.code(code)) }
        if let error = value("error_description") ?? value("error") {
            // GoTrue form-encodes the redirect query, so spaces arrive as '+'.
            let message = error.replacingOccurrences(of: "+", with: " ")
            return .callback(.error(String(message.prefix(300))))
        }
        return .badRequest
    }

    // MARK: - Queue-isolated internals

    private func startOnQueue(_ continuation: CheckedContinuation<Void, Error>) {
        guard listener == nil, result == nil, let nwPort = NWEndpoint.Port(rawValue: port) else {
            continuation.resume(throwing: ServerError.failed)
            return
        }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)
        parameters.acceptLocalOnly = true
        // SO_REUSEADDR: lets the bind succeed while 53789 sits in TIME_WAIT or is the ephemeral source
        // port of some unrelated outbound connection. A second listener on 127.0.0.1:53789 still fails.
        parameters.allowLocalEndpointReuse = true

        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            continuation.resume(throwing: Self.map(error, port: port))
            return
        }
        self.listener = listener
        readyContinuation = continuation

        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.readyContinuation?.resume()
                self.readyContinuation = nil
            case .failed(let error), .waiting(let error):
                let mapped = Self.map(error, port: self.port)
                if let ready = self.readyContinuation {
                    self.readyContinuation = nil
                    ready.resume(throwing: mapped)
                }
                self.finish(.failure(mapped))
            case .cancelled:
                if let ready = self.readyContinuation {
                    self.readyContinuation = nil
                    ready.resume(throwing: CancellationError())
                }
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.start(queue: queue)
    }

    private static func map(_ error: Error, port: UInt16) -> ServerError {
        if case .posix(let code) = error as? NWError, code == .EADDRINUSE {
            return .portInUse(port)
        }
        return .failed
    }

    private func accept(_ connection: NWConnection) {
        guard result == nil else {
            connection.cancel()
            return
        }
        connections[ObjectIdentifier(connection)] = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .failed, .cancelled:
                self.connections[ObjectIdentifier(connection)] = nil
            default:
                break
            }
        }
        connection.start(queue: queue)
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buffer[buffer.startIndex..<end.lowerBound], as: UTF8.self)
                self.handle(head: head, on: connection)
            } else if error != nil || isComplete || buffer.count > Self.maxHeaderBytes {
                connection.cancel()
            } else {
                self.receive(on: connection, buffer: buffer)
            }
        }
    }

    private func handle(head: String, on connection: NWConnection) {
        guard result == nil else {
            connection.cancel()
            return
        }
        switch Self.parse(head: head, expectedPath: path) {
        case .callback(let outcome):
            respond(on: connection, status: "200 OK", body: Self.page(for: outcome))
            finish(.success(outcome), keeping: connection)
        case .notFound:
            respond(on: connection, status: "404 Not Found", body: "Not found")
        case .badRequest:
            respond(on: connection, status: "400 Bad Request", body: "Bad request")
        case .methodNotAllowed:
            respond(on: connection, status: "405 Method Not Allowed", body: "Method not allowed")
        }
    }

    private func respond(on connection: NWConnection, status: String, body: String) {
        let bodyData = Data(body.utf8)
        let contentType = body.hasPrefix("<!doctype") ? "text/html; charset=utf-8" : "text/plain; charset=utf-8"
        let header = "HTTP/1.1 \(status)\r\n" +
            "Content-Type: \(contentType)\r\n" +
            "Content-Length: \(bodyData.count)\r\n" +
            "Cache-Control: no-store\r\n" +
            "Referrer-Policy: no-referrer\r\n" +
            "Connection: close\r\n\r\n"
        connection.send(content: Data(header.utf8) + bodyData, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    /// Records the result once, wakes the waiter and tears everything down. `keeping` is the
    /// connection still sending the final page; it closes itself when the send completes.
    private func finish(_ outcome: Result<Outcome, Error>, keeping: NWConnection? = nil) {
        guard result == nil else { return }
        result = outcome
        listener?.cancel()
        listener = nil
        for (id, connection) in connections where connection !== keeping {
            connection.cancel()
            connections[id] = nil
        }
        waiter?.resume(with: outcome)
        waiter = nil
    }

    private static func page(for outcome: Outcome) -> String {
        let (title, message): (String, String)
        switch outcome {
        case .code:
            (title, message) = ("Signed in", "You can close this tab and return to macSteam+.")
        case .error(let description):
            (title, message) = ("Sign-in failed", htmlEscape(description))
        }
        return """
        <!doctype html>
        <html><head><meta charset="utf-8"><title>macSteam+</title>
        <style>body{font-family:-apple-system,system-ui,sans-serif;display:flex;align-items:center;\
        justify-content:center;height:100vh;margin:0}div{text-align:center}</style></head>
        <body><div><h1>\(title)</h1><p>\(message)</p></div></body></html>
        """
    }

    private static func htmlEscape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
