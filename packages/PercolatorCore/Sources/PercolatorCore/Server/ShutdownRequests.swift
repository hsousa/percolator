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
}
