import Foundation
import Synchronization

/// Holds the studies of a run back while it is paused.
///
/// `wait()` returns at once unless the gate is paused; then it returns when
/// the gate is resumed or opened for good, or when the waiting task is
/// cancelled. Every state change happens under one lock and continuations are
/// resumed outside it.
public final class PauseGate: Sendable {
    private struct State {
        var isPaused = false
        var isOpenForGood = false
        var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    }

    private let state = Mutex(State())

    public init() {}

    public var isPaused: Bool {
        state.withLock { $0.isPaused }
    }

    public func pause() {
        state.withLock { state in
            if !state.isOpenForGood { state.isPaused = true }
        }
    }

    public func resume() {
        releaseWaiters { $0.isPaused = false }
    }

    /// Resumes everything that waits and never pauses again: the run is ending.
    public func openForGood() {
        releaseWaiters { state in
            state.isPaused = false
            state.isOpenForGood = true
        }
    }

    public func wait() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let mustWait = state.withLock { state -> Bool in
                    guard state.isPaused, !Task.isCancelled else { return false }
                    state.waiters[id] = continuation
                    return true
                }
                if !mustWait { continuation.resume() }
            }
        } onCancel: {
            let continuation = state.withLock { $0.waiters.removeValue(forKey: id) }
            continuation?.resume()
        }
    }

    private func releaseWaiters(_ change: (inout State) -> Void) {
        let released = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            change(&state)
            let waiters = Array(state.waiters.values)
            state.waiters.removeAll()
            return waiters
        }
        for continuation in released { continuation.resume() }
    }
}
