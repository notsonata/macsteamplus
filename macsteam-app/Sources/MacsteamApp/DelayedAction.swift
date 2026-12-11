// A one-shot timer on the main actor that a newer schedule or a cancel replaces.
import Foundation

/// Runs one action after a delay. Scheduling again replaces the pending action and
/// `cancel()` drops it, so a stale timer can never fire after the state it belonged to
/// has changed. Used for the import confirmation that clears itself.
@MainActor
final class DelayedAction {
    private var task: Task<Void, Never>?

    /// An action is waiting for its delay to pass.
    private(set) var isPending = false

    func schedule(after delay: TimeInterval, _ action: @escaping @MainActor () -> Void) {
        cancel()
        isPending = true
        task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.isPending = false
            self.task = nil
            action()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        isPending = false
    }
}
