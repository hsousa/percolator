import Foundation
import Synchronization
import PercolatorProtocol

// What one `RemoteConnector.connect` keeps track of while it tries its routes.

/// Why the routes tried so far failed: a different host key on any typed route is the key problem; otherwise the last
/// error (dial, handshake, timeout, or another key on a host-origin route: `RemoteConnectError.unexpectedHostKey`) is
/// reported.
struct RouteFailures {
    /// The first typed route that showed another key than the expected one (base64 keys).
    var mismatch: (expected: String, actual: String)?
    /// The first route that refused the invitation in its invited handshake (#176). Unauthenticated (anyone on a route
    /// can send it), so it counts only when no route worked, and after a key mismatch.
    var refusal: InvitationRefusal?
    var last: (any Error)?
}

/// Runs `operation`, throwing `timeoutError` if it takes longer than `limit` (it is cancelled then and not waited for).
func within<T: Sendable>(
    _ limit: Duration, orThrow timeoutError: any Error, _ operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    guard let value = try await within(limit, operation) else { throw timeoutError }
    return value
}

/// Runs `operation`; nil if it takes longer than `limit`. At the deadline (or when the caller is cancelled) the
/// operation is cancelled and abandoned, not waited for: one that ignores cancellation (a dial the OS hasn't given up
/// on) can't hold the caller past `limit`. Whatever it opens late is its own to close (`OpenedTransport`).
func within<T: Sendable>(_ limit: Duration, _ operation: @escaping @Sendable () async throws -> T) async throws -> T? {
    let outcome = FirstOutcome<T?>()
    let work = Task {
        do { outcome.settle(.success(try await operation())) } catch { outcome.settle(.failure(error)) }
    }
    let deadline = Task {
        do {
            try await Task.sleep(for: limit)
            outcome.settle(.success(nil))
        } catch {
            // Cancelled: the operation finished first.
        }
    }
    defer {
        work.cancel()
        deadline.cancel()
    }
    let first = try await withTaskCancellationHandler {
        try await outcome.value()
    } onCancel: {
        outcome.settle(.failure(CancellationError()))
    }
    try Task.checkCancellation()
    return first
}

/// The first of several racing results; later ones are dropped.
private final class FirstOutcome<T: Sendable>: Sendable {
    private struct State {
        var result: Result<T, any Error>?
        var waiter: CheckedContinuation<T, any Error>?
    }
    private let state = Mutex(State())

    func settle(_ result: Result<T, any Error>) {
        let waiter = state.withLock { state -> CheckedContinuation<T, any Error>? in
            guard state.result == nil else { return nil }
            state.result = result
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume(with: result)
    }

    /// Waits for the first result (one waiter).
    func value() async throws -> T {
        try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<T, any Error>) in
            let result = state.withLock { state -> Result<T, any Error>? in
                if state.result == nil { state.waiter = waiter }
                return state.result
            }
            if let result { waiter.resume(with: result) }
        }
    }
}

/// The routes one `connect` tries: each gets its own `OpenedTransport`, so a dial abandoned at its deadline that
/// returns later closes what it opened instead of handing it to the next route. Cancelling cancels the current one.
final class RouteAttempts: Sendable {
    private struct State {
        var current: OpenedTransport?
        var cancelled = false
    }
    private let state = Mutex(State())

    /// A fresh `OpenedTransport` for the next route (already cancelled if the connect was).
    func next() -> OpenedTransport {
        let opened = OpenedTransport()
        let cancelled = state.withLock { state in
            state.current = opened
            return state.cancelled
        }
        if cancelled { opened.cancel() }
        return opened
    }

    func cancel() {
        let current = state.withLock { state in
            state.cancelled = true
            return state.current
        }
        current?.cancel()
    }

    /// Closes the current route's connection.
    func close() async {
        await state.withLock { $0.current }?.close()
    }
}

/// What one route attempt has opened so far, closed on failure or when the attempt is cancelled.
final class OpenedTransport: Sendable {
    private struct State {
        var transport: (any FrameTransport)?
        var client: DaemonClient?
        var cancelled = false
        /// Handed over to the caller: cancelling the attempt no longer closes it.
        var committed = false
    }
    private let state = Mutex(State())

    /// Hands the connection over unless the attempt was cancelled first (then it is already closed).
    func commit() -> Bool {
        state.withLock { state in
            guard !state.cancelled else { return false }
            state.committed = true
            return true
        }
    }

    /// After cancellation, whatever arrives is closed at once (a dial that finishes anyway).
    func set(_ transport: any FrameTransport) {
        let cancelled = state.withLock { state -> Bool in
            state.transport = transport
            return state.cancelled
        }
        if cancelled { transport.cancel() }
    }

    func set(_ client: DaemonClient) {
        state.withLock { $0.client = client }
    }

    /// Synchronous for the transport (the client sees its connection end); `close()` also settles the client.
    func cancel() {
        let transport = state.withLock { state -> (any FrameTransport)? in
            guard !state.committed else { return nil }
            state.cancelled = true
            return state.transport
        }
        transport?.cancel()
    }

    /// Closes what is open; anything set later (an abandoned dial returning) is closed at once.
    func close() async {
        let (transport, client) = state.withLock { state in
            state.cancelled = true
            defer { (state.transport, state.client) = (nil, nil) }
            return (state.transport, state.client)
        }
        transport?.cancel()
        await client?.close()
    }
}
