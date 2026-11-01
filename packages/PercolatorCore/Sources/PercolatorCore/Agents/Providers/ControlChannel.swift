import Foundation
import PercolatorProtocol

/// Correlates the requests the daemon sends a provider's process with its answers; one per process generation.
///
/// An answer that arrives before its request is awaited is kept until it is; an answer for an id this channel never
/// issued (or one already settled, say by its timeout) is ignored. Once the process is gone (`failAll`) every pending
/// and later await fails at once.
actor ControlChannel {
    typealias Outcome = Result<JSONValue, ProviderFailure>

    private let timeout: Duration
    private let clock: any Clock<Duration>
    private var counter = 0
    /// Issued and not yet settled.
    private var open: Set<String> = []
    private var early: [String: Outcome] = [:]
    private var waiting: [String: CheckedContinuation<Outcome, Never>] = [:]
    /// Set by `failAll`: the reason every await fails with from then on.
    private var closed: String?

    init(timeout: Duration = .seconds(10), clock: any Clock<Duration> = ContinuousClock()) {
        self.timeout = timeout
        self.clock = clock
    }

    func newRequestID() -> String {
        counter += 1
        let id = "percolator-ctl-\(counter)"
        open.insert(id)
        return id
    }

    /// The provider's answer to `id`, or `.failure(.timeout)` when none came within `timeout` (nil: the channel's).
    func `await`(_ id: String, timeout: Duration? = nil) async -> Outcome {
        if let outcome = early.removeValue(forKey: id) {
            open.remove(id)
            return outcome
        }
        if let closed {
            open.remove(id)
            return .failure(ProviderFailure(message: closed))
        }
        guard open.contains(id), waiting[id] == nil else { return .failure(ProviderFailure(message: "unknown request \(id)")) }
        let clock = clock
        let timeout = timeout ?? self.timeout
        let timer = Task { [weak self] in
            do { try await clock.sleep(for: timeout) } catch { return }
            await self?.resolve(id, .failure(.timeout))
        }
        defer { timer.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Outcome, Never>) in
                // No suspension since the caller's checks, so the cancel task below can only run after this registers.
                if Task.isCancelled {
                    open.remove(id)
                    continuation.resume(returning: Self.cancelled)
                } else {
                    waiting[id] = continuation
                }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private static let cancelled = Outcome.failure(ProviderFailure(message: "cancelled"))

    /// The awaiter of `id` was cancelled: it fails now and the id is settled, so a later answer is ignored.
    private func cancel(_ id: String) {
        guard let waiter = waiting.removeValue(forKey: id) else { return }
        open.remove(id)
        waiter.resume(returning: Self.cancelled)
    }

    func resolve(_ id: String, _ outcome: Outcome) {
        guard open.contains(id) else { return }
        if let waiter = waiting.removeValue(forKey: id) {
            open.remove(id)
            waiter.resume(returning: outcome)
        } else if early[id] == nil {
            early[id] = outcome
        }
    }

    /// The process exited: every pending request fails with `reason`, and so does every later await.
    func failAll(_ reason: String) {
        closed = reason
        let waiters = waiting
        waiting = [:]
        for (id, waiter) in waiters {
            open.remove(id)
            waiter.resume(returning: .failure(ProviderFailure(message: reason)))
        }
    }
}
