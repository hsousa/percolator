import PercolatorProtocol
import Synchronization

/// Where `daemon.shutdown` goes (#110): the executable points it at its `ShutdownCoordinator`. Without a handler (tests,
/// an embedded daemon) the request is refused.
public final class ShutdownRequests: Sendable {
    public typealias Handler = @Sendable (_ restart: Bool) -> Bool
    /// Called once the request's `daemon.stopping` notice is published (or could not be), whatever happened: lets the
    /// stop begin.
    public typealias Release = @Sendable () -> Void
    private let handler = Mutex<(handler: Handler, release: Release)?>(nil)

    public init() {}

    func set(_ handler: @escaping Handler, release: @escaping Release) {
        self.handler.withLock { $0 = (handler, release) }
    }

    /// Whether anything handles requests (else a stop, now or when idle, is refused).
    var isHandled: Bool { handler.withLock { $0 != nil } }

    /// true: this request started the shutdown; false: one is already under way; nil: nothing handles requests.
    func request(restart: Bool) -> Bool? {
        handler.withLock { $0 }.map { $0.handler(restart) }
    }
}

extension ShutdownRequests {
    /// Starts the stop of the shutdown this connection's request claimed.
    func release() {
        handler.withLock { $0 }?.release()
    }

    /// A requested stop (`daemon.shutdown`, or a drain that found its agents idle): claims the shutdown, publishes
    /// `daemon.stopping` through `store`, then releases the stop (the coordinator's grace runs from after the notice).
    /// Same answer as `request`.
    func stop(restart: Bool, store: StateStore) async -> Bool? {
        guard let started = request(restart: restart) else { return nil }
        // Only the request that started it is announced.
        if started {
            // The stop is released only after the notice is out, and always (defer), so it never stays unstarted.
            defer { release() }
            await store.publishNotice(.daemonStopping(DaemonStopping(restart: restart)))
        }
        return started
    }
}
