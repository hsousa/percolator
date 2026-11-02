import Foundation
import PercolatorProtocol
import Synchronization

/// `link.preview`: normalises the URL, serves the cache, shares one in-flight lookup per URL and runs the providers in
/// order with at most `maxConcurrent` lookups at once. Successes are cached `successTTL`, `previewUnavailable` `failureTTL`;
/// `invalidRequest` and cancellation never.
actor LinkPreviewService {
    private struct Entry {
        let result: Result<LinkPreview, ProtocolError>
        let expires: Date
        let order: UInt64
    }

    private let providers: [any LinkPreviewProvider]
    private let now: @Sendable () -> Date
    private let capacity: Int
    private let successTTL: TimeInterval
    private let failureTTL: TimeInterval
    private let slots: LookupSlots
    private var entries: [String: Entry] = [:]
    private var inFlight: [String: SharedLookup] = [:]
    private var insertions: UInt64 = 0
    /// Lookups that ended, outcome stored or dropped (tests).
    private(set) var completedLookups = 0

    init(
        providers: [any LinkPreviewProvider], now: @escaping @Sendable () -> Date = Date.init,
        capacity: Int = 256, successTTL: Duration = .seconds(300), failureTTL: Duration = .seconds(60), maxConcurrent: Int = 4
    ) {
        self.providers = providers
        self.now = now
        self.capacity = capacity
        self.successTTL = successTTL.timeInterval
        self.failureTTL = failureTTL.timeInterval
        slots = LookupSlots(limit: maxConcurrent)
    }

    /// The answer's `url` is `raw` as requested; the cache and the providers use the normalised URL.
    func preview(_ raw: String) async throws -> LinkPreview {
        let url = try LinkPreviewURL.normalized(raw)
        let key = url.absoluteString
        if let entry = entries[key] {
            if entry.expires > now() { return Self.answer(try entry.result.get(), for: raw) }
            entries[key] = nil
        }
        try Task.checkCancellation()
        let (lookup, waiter) = join(key, url: url)
        let preview = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { lookup.attach(waiter, $0) }
        } onCancel: {
            lookup.leave(waiter)
        }
        return Self.answer(preview, for: raw)
    }

    private static func answer(_ preview: LinkPreview, for raw: String) -> LinkPreview {
        var answer = preview
        answer.url = raw
        return answer
    }

    /// Callers waiting on `url`'s in-flight lookup (tests).
    func waiters(on url: String) -> Int {
        inFlight[url]?.waiterCount ?? 0
    }

    /// Lookups waiting for a slot (tests).
    var queuedLookups: Int { slots.queued }

    // MARK: Internals

    /// Joins the live lookup for `key`, or starts one (a lookup every waiter left is abandoned: it is replaced).
    private func join(_ key: String, url: URL) -> (SharedLookup, UInt64) {
        if let existing = inFlight[key], let waiter = existing.reserve() { return (existing, waiter) }
        let lookup = SharedLookup()
        // Reserved before the task exists, so nothing can abandon the lookup before its first waiter attaches.
        guard let waiter = lookup.reserve() else { preconditionFailure("a new lookup has no waiters to have left") }
        inFlight[key] = lookup
        let task = Task {
            let result: Result<LinkPreview, any Error>
            do {
                result = .success(try await self.resolve(url))
            } catch {
                result = .failure(error)
            }
            self.complete(key, lookup: lookup, result: result)
        }
        lookup.setTask(task)
        return (lookup, waiter)
    }

    private func resolve(_ url: URL) async throws -> LinkPreview {
        try await slots.acquire()
        defer { slots.release() }
        for provider in providers {
            try Task.checkCancellation()
            if let preview = try await provider.preview(for: url) { return preview }
        }
        throw ProtocolError(code: .previewUnavailable, message: "no preview")
    }

    private func complete(_ key: String, lookup: SharedLookup, result: Result<LinkPreview, any Error>) {
        completedLookups += 1
        if inFlight[key] === lookup { inFlight[key] = nil }
        // Abandoned (every waiter left): the outcome may be the cancellation's doing; store nothing.
        guard !lookup.isAbandoned else {
            lookup.finish(.failure(CancellationError()))
            return
        }
        let stored: Result<LinkPreview, ProtocolError>
        switch result {
        case .success(let preview):
            stored = .success(preview)
        case .failure(let error as ProtocolError) where error.code == .previewUnavailable:
            stored = .failure(error)
        case .failure(is CancellationError):
            // Not abandoned, so nobody cancelled it: the provider's own doing. A miss for the waiters, never cached.
            lookup.finish(.failure(ProtocolError(code: .previewUnavailable, message: "preview cancelled")))
            return
        case .failure(let error as ProtocolError):
            stored = .failure(ProtocolError(code: .previewUnavailable, message: error.message))
        case .failure:
            stored = .failure(ProtocolError(code: .previewUnavailable, message: "preview failed"))
        }
        store(key, stored)
        lookup.finish(stored.mapError { $0 as any Error })
    }

    private func store(_ key: String, _ result: Result<LinkPreview, ProtocolError>) {
        let ttl = if case .success = result { successTTL } else { failureTTL }
        insertions += 1
        entries[key] = Entry(result: result, expires: now().addingTimeInterval(ttl), order: insertions)
        guard entries.count > capacity else { return }
        let current = now()
        entries = entries.filter { $0.value.expires > current }
        while entries.count > capacity, let oldest = entries.min(by: { $0.value.order < $1.value.order })?.key {
            entries[oldest] = nil
        }
    }
}

/// One lookup shared by every caller asking for its URL. Each caller is a waiter; leaving (cancellation) resumes only that
/// caller, and the last one to leave cancels the lookup. Lock-based so `onCancel` acts synchronously.
private final class SharedLookup: Sendable {
    private struct State {
        var next: UInt64 = 0
        var active: Set<UInt64> = []
        var left: Set<UInt64> = []
        var continuations: [UInt64: CheckedContinuation<LinkPreview, any Error>] = [:]
        var outcome: Result<LinkPreview, any Error>?
        var abandoned = false
        var task: Task<Void, Never>?
    }

    private let state = Mutex(State())

    var isAbandoned: Bool { state.withLock { $0.abandoned } }
    var waiterCount: Int { state.withLock { $0.active.count } }

    func setTask(_ task: Task<Void, Never>) {
        state.withLock { $0.task = task }
    }

    /// A new waiter's id; nil once the lookup is abandoned.
    func reserve() -> UInt64? {
        state.withLock { state in
            guard !state.abandoned else { return nil }
            state.next += 1
            state.active.insert(state.next)
            return state.next
        }
    }

    func attach(_ waiter: UInt64, _ continuation: CheckedContinuation<LinkPreview, any Error>) {
        let immediate: Result<LinkPreview, any Error>? = state.withLock { state in
            if state.left.remove(waiter) != nil { return .failure(CancellationError()) }
            if let outcome = state.outcome { return outcome }
            state.continuations[waiter] = continuation
            return nil
        }
        if let immediate { continuation.resume(with: immediate) }
    }

    func leave(_ waiter: UInt64) {
        let (continuation, cancel) = state.withLock { state -> (CheckedContinuation<LinkPreview, any Error>?, Task<Void, Never>?) in
            guard state.outcome == nil, state.active.remove(waiter) != nil else { return (nil, nil) }
            let continuation = state.continuations.removeValue(forKey: waiter)
            if continuation == nil { state.left.insert(waiter) }
            guard state.active.isEmpty else { return (continuation, nil) }
            state.abandoned = true
            return (continuation, state.task)
        }
        continuation?.resume(throwing: CancellationError())
        cancel?.cancel()
    }

    func finish(_ outcome: Result<LinkPreview, any Error>) {
        let waiting = state.withLock { state in
            state.outcome = outcome
            state.active = []
            defer { state.continuations = [:] }
            return Array(state.continuations.values)
        }
        for continuation in waiting { continuation.resume(with: outcome) }
    }
}

/// A counting semaphore whose waits end with `CancellationError` when their task is cancelled.
private final class LookupSlots: Sendable {
    private struct State {
        var running = 0
        var next: UInt64 = 0
        var queue: [(id: UInt64, continuation: CheckedContinuation<Void, any Error>)] = []
        // Ids handed out whose continuation is not queued yet; a cancel in that gap is noted in `cancelled`.
        var pending: Set<UInt64> = []
        var cancelled: Set<UInt64> = []
    }

    private let limit: Int
    private let state = Mutex(State())

    init(limit: Int) {
        self.limit = max(1, limit)
    }

    var queued: Int { state.withLock { $0.queue.count } }

    func acquire() async throws {
        let id: UInt64? = state.withLock { state in
            if state.running < limit {
                state.running += 1
                return nil
            }
            state.next += 1
            state.pending.insert(state.next)
            return state.next
        }
        guard let id else { return }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let cancelled = state.withLock { state -> Bool in
                    state.pending.remove(id)
                    if state.cancelled.remove(id) != nil { return true }
                    state.queue.append((id, continuation))
                    return false
                }
                if cancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let waiting = state.withLock { state -> CheckedContinuation<Void, any Error>? in
                if let index = state.queue.firstIndex(where: { $0.id == id }) { return state.queue.remove(at: index).continuation }
                if state.pending.contains(id) { state.cancelled.insert(id) }
                return nil
            }
            waiting?.resume(throwing: CancellationError())
        }
    }

    /// Hands the slot to the oldest queued waiter, or frees it.
    func release() {
        let next = state.withLock { state -> CheckedContinuation<Void, any Error>? in
            guard !state.queue.isEmpty else {
                state.running -= 1
                return nil
            }
            return state.queue.removeFirst().continuation
        }
        next?.resume()
    }
}

private extension Duration {
    var timeInterval: TimeInterval {
        let (seconds, attoseconds) = components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }
}
