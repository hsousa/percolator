import Foundation
import Network
import PercolatorProtocol
import Synchronization

/// Holds a real TCP port by listening on it (default `127.0.0.1`), so a test can make a port "taken" or find free ones.
final class LocalPortHolder: Sendable {
    private let listener: NWListener
    let port: UInt16
    private let cancelled = OneShotSignal()

    /// Binds `port` (nil = any free port) on `host` (`127.0.0.1`, `::1`, `0.0.0.0`, …; nil = every interface,
    /// dual-stack `[::]`, as a Node server without a host) and returns once it is listening; throws when it cannot.
    init(port requested: UInt16? = nil, host: String? = "127.0.0.1") async throws {
        let endpoint = requested.flatMap(NWEndpoint.Port.init(rawValue:)) ?? .any
        let nw: NWListener
        if let host {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(host), port: endpoint)
            nw = try NWListener(using: parameters)
        } else {
            nw = try NWListener(using: .tcp, on: endpoint)
        }
        nw.newConnectionHandler = { $0.cancel() }
        listener = nw
        let cancelled = cancelled
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, any Error>) in
            let once = ResumeOnce()
            nw.stateUpdateHandler = { update in
                switch update {
                case .ready:
                    if once.claim() { ready.resume() }
                case .failed(let error), .waiting(let error):
                    if once.claim() {
                        nw.cancel()
                        ready.resume(throwing: error)
                    }
                case .cancelled:
                    cancelled.fire()
                    if once.claim() { ready.resume(throwing: CancellationError()) }
                default:
                    break
                }
            }
            nw.start(queue: DispatchQueue(label: "percolator.test.port-holder"))
        }
        port = nw.port?.rawValue ?? 0
    }

    /// Stops listening without waiting (a test's last use of the port). `NWListener.cancel()` frees the port
    /// asynchronously (well over 50 ms under load): a test that binds the port again uses `close()`.
    func release() { listener.cancel() }

    /// Stops listening and returns once the listener is `.cancelled` (the port is free again).
    func close() async {
        listener.cancel()
        await cancelled.wait()
    }
}

/// A one-shot signal: `wait()` returns once `fire()` ran (at once if it already did).
final class OneShotSignal: Sendable {
    private struct State {
        var fired = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }
    private let state = Mutex(State())

    func fire() {
        let waiters = state.withLock { s in
            s.fired = true
            defer { s.waiters = [] }
            return s.waiters
        }
        waiters.forEach { $0.resume() }
    }

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let done = state.withLock { s -> Bool in
                if s.fired { return true }
                s.waiters.append(continuation)
                return false
            }
            if done { continuation.resume() }
        }
    }
}
