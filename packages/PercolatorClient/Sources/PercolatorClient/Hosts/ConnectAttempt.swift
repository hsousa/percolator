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

extension RouteFailures {
    mutating func record(_ outcome: RouteOutcome) {
        switch outcome {
        case .reached: break
        case .down(let error): last = error
        case .refused(let reason, let error):
            refusal = refusal ?? reason
            last = error
        case .mismatch(let expected, let actual): mismatch = mismatch ?? (expected, actual)
        }
    }
}

/// What one route's attempt came to (its connection is closed unless `.reached`).
enum RouteOutcome: Sendable {
    /// The key checked out: the route may say hello.
    case reached(SecureTransport, unpinned: String?)
    /// Down, silent, a broken handshake, or another key on a host-origin route.
    case down(any Error)
    /// The invited handshake was refused (unauthenticated: a verdict only if no route works).
    case refused(InvitationRefusal, any Error)
    /// Another key than the expected one (base64 keys).
    case mismatch(expected: String, actual: String)
}

struct RouteAttempt: Sendable {
    let route: RemoteRoute
    /// The unspent invitation the route's handshake used (its hello must use the same).
    let invited: PairingInvitation?
    let opened: OpenedTransport
    let outcome: RouteOutcome
}

/// Races a host's routes (#428): the first starts at once, each next one `stagger` after the previous one started or
/// as soon as one fails, so a dead or slow route never holds up a working one for its whole handshake timeout. The
/// first route to reach the host wins; every other attempt is cancelled, and one that reached anyway is closed.
struct RouteRace {
    let routes: [RemoteRoute]
    let stagger: Duration
    let clock: any Clock<Duration>
    /// Tries one route; never throws (cancellation is a `.down`).
    let attempt: @Sendable (RemoteRoute) async -> RouteAttempt

    private enum Event: Sendable {
        case done(RouteAttempt)
        /// A stagger timer (its generation) ran out.
        case tick(Int)
    }

    /// The winner (every other attempt finished and closed by then), or nil with the reasons in `failures` (in the
    /// order the attempts finished). Starts nothing once cancelled.
    func run(failures: inout RouteFailures) async -> RouteAttempt? {
        await withTaskGroup(of: Event.self) { group in
            var next = 0
            var running = 0
            var timer = 0
            var winner: RouteAttempt?
            func launch() {
                let route = routes[next]
                next += 1
                running += 1
                group.addTask { [attempt] in .done(await attempt(route)) }
            }
            /// A new timer for the next route; any older one is ignored when it fires.
            func arm() {
                guard next < routes.count else { return }
                timer += 1
                let generation = timer
                group.addTask { [stagger, clock] in
                    try? await clock.sleep(for: stagger)
                    return .tick(generation)
                }
            }
            if stagger <= .zero {
                while next < routes.count { launch() }
            } else if !routes.isEmpty {
                launch()
                arm()
            }
            while let event = await group.next() {
                switch event {
                case .tick(let generation):
                    guard winner == nil, generation == timer, next < routes.count, !Task.isCancelled else { continue }
                    launch()
                    arm()
                case .done(let done):
                    running -= 1
                    if case .reached = done.outcome {
                        if winner == nil {
                            winner = done
                            group.cancelAll()
                        } else {
                            await done.opened.close()
                        }
                        continue
                    }
                    guard winner == nil else { continue }
                    failures.record(done.outcome)
                    if next < routes.count, !Task.isCancelled {
                        launch()
                        arm()
                    } else if running == 0 {
                        group.cancelAll() // only a timer is left
                    }
                }
            }
            return winner
        }
    }
}

/// The routes one `connect` tries: each gets its own `OpenedTransport`, so a dial abandoned at its deadline that
/// returns later closes what it opened instead of handing it to another route. Cancelling cancels every one.
final class RouteAttempts: Sendable {
    private struct State {
        var opened: [OpenedTransport] = []
        var cancelled = false
    }
    private let state = Mutex(State())

    /// A fresh `OpenedTransport` for the next route (already cancelled if the connect was).
    func next() -> OpenedTransport {
        let opened = OpenedTransport()
        let cancelled = state.withLock { state in
            state.opened.append(opened)
            return state.cancelled
        }
        if cancelled { opened.cancel() }
        return opened
    }

    func cancel() {
        let opened = state.withLock { state in
            state.cancelled = true
            return state.opened
        }
        for each in opened { each.cancel() }
    }

    /// Closes every route's connection.
    func close() async {
        for opened in state.withLock({ $0.opened }) { await opened.close() }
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
