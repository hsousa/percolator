/// `daemon.shutdown`'s params (#110). Local connections only. Added in 36.
public struct DaemonShutdownParams: Codable, Hashable, Sendable {
    /// launchd starts the daemon again (exit 75) rather than leaving it stopped (exit 0). Missing means false.
    public var restart: Bool?

    public init(restart: Bool? = nil) {
        self.restart = restart
    }

    /// `restart`, with a missing value read as false.
    public var restarts: Bool { restart ?? false }
}

/// The `daemon.stopping` notice: a requested shutdown is about to run. Carries no state; local connections only. Added in 36.
public struct DaemonStopping: Codable, Hashable, Sendable {
    public var restart: Bool

    public init(restart: Bool) {
        self.restart = restart
    }
}
