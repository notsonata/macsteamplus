import Foundation

// The sign-in attempt that the LuaTools account UI shows (fetch controls on the Import and
// Trending pages, and Settings). One attempt runs at a time for the whole app, so every view
// shows the same "waiting" state and any of them can cancel it. The work itself is in
// LuaToolsAuth; this only owns the Task and a message for the UI.

@MainActor
final class LuaToolsSignIn {
    static let shared = LuaToolsSignIn()
    /// Posted on the main thread when an attempt starts, finishes, fails or is cancelled.
    static let didChange = Notification.Name("LuaToolsSignInDidChange")

    enum State: Equatable {
        case idle
        /// Waiting for the browser to return from Discord.
        case discord
        /// Redeeming a /login code.
        case code
    }

    private(set) var state: State = .idle
    /// Why the last attempt did not sign in (an error, or "cancelled"); nil after a success.
    private(set) var lastMessage: String?

    private var task: Task<Void, Never>?
    // Bumped by every start and cancel, so an attempt that finishes after being cancelled
    // can't change the state of a newer one.
    private var generation = 0

    private init() {}

    var isBusy: Bool { state != .idle }

    func startDiscord() {
        run(.discord) { try await LuaToolsAuth.shared.signInWithDiscord() }
    }

    func start(code: String) {
        run(.code) { try await LuaToolsAuth.shared.signIn(code: code) }
    }

    /// Cancels the running attempt. The Discord wait stops and its local listener closes.
    func cancel() {
        guard state != .idle else { return }
        generation += 1
        task?.cancel() // kept, so a new attempt waits for this one to unwind first
        state = .idle
        lastMessage = "Sign-in cancelled."
        post()
    }

    private func run(_ newState: State, _ work: @escaping @MainActor () async throws -> Void) {
        guard state == .idle else { return }
        generation += 1
        let mine = generation
        let previous = task
        state = newState
        lastMessage = nil
        post()
        task = Task { [weak self] in
            await previous?.value // a cancelled attempt still holds LuaToolsAuth's single-flight guard
            var failure: String?
            if !Task.isCancelled {
                do {
                    try await work()
                } catch is CancellationError {
                    failure = "Sign-in cancelled."
                } catch {
                    failure = error.localizedDescription
                }
            }
            guard let self, self.generation == mine, !Task.isCancelled else { return }
            self.task = nil
            self.state = .idle
            self.lastMessage = failure
            self.post()
        }
    }

    private func post() {
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}
