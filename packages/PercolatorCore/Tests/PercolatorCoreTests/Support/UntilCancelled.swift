import Synchronization

/// `body`'s result, or nil as soon as the caller is cancelled (the test's time limit), even when `body` never ends: a wait
/// on a process that never runs (an exec held before dyld, #460) or on a task's `.value`, neither of which observes
/// cancellation. `body` runs in its own task, cancelled too, and may outlive the call (the run's reap ends what it waits on).
@discardableResult
func untilCancelled<T: Sendable>(_ body: @escaping @Sendable () async -> T) async -> T? {
    let slot = ResumeOnce<T?>()
    let work = Task { slot.resume(await body()) }
    return await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
            slot.set(continuation)
        }
    } onCancel: {
        work.cancel()
        slot.resume(nil)
    }
}

/// `task.value` (its error rethrown), or nil once the caller is cancelled; cancels `task` then.
func untilCancelled<T: Sendable>(_ task: Task<T, any Error>) async throws -> T? {
    let result = await untilCancelled { await task.result }
    task.cancel()
    return try result?.get()
}

/// `task.value`, or nil once the caller is cancelled; cancels `task` then.
@discardableResult
func untilCancelled<T: Sendable>(_ task: Task<T, Never>) async -> T? {
    let value = await untilCancelled { await task.value }
    if value == nil { task.cancel() }
    return value
}

/// A continuation resumed exactly once, by whichever comes first: the value, or a resume before it was even set.
private final class ResumeOnce<T: Sendable>: Sendable {
    private struct State {
        var continuation: CheckedContinuation<T, Never>?
        /// The value resumed before `set` (at most one).
        var early: [T] = []
        var done = false
    }

    private let state = Mutex(State())

    func set(_ continuation: CheckedContinuation<T, Never>) {
        let early: [T] = state.withLock { state in
            if state.early.isEmpty { state.continuation = continuation } else { state.done = true }
            return state.early
        }
        if let value = early.first { continuation.resume(returning: value) }
    }

    func resume(_ value: T) {
        let continuation: CheckedContinuation<T, Never>? = state.withLock { state in
            guard !state.done, state.early.isEmpty else { return nil }
            guard let continuation = state.continuation else {
                state.early = [value]
                return nil
            }
            state.done = true
            state.continuation = nil
            return continuation
        }
        continuation?.resume(returning: value)
    }
}
