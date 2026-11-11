/// `daemon.shutdown`'s params (#110). Local connections only. Added in 36.
public struct DaemonShutdownParams: Codable, Hashable, Sendable {
    /// launchd starts the daemon again (exit 75) rather than leaving it stopped (exit 0). Missing means false.
    public var restart: Bool?
    /// Wait until no agent is busy first (`DaemonDrain`; cancelled by `daemon.cancelDrain`). Missing means false: stop
    /// now, which also ends a drain under way. Added in 89 (#494).
    public var whenIdle: Bool?

    public init(restart: Bool? = nil, whenIdle: Bool? = nil) {
        self.restart = restart
        self.whenIdle = whenIdle
    }

    /// `restart`, with a missing value read as false.
    public var restarts: Bool { restart ?? false }
    /// `whenIdle`, with a missing value read as false.
    public var waitsForIdle: Bool { whenIdle ?? false }

    private enum CodingKeys: String, CodingKey { case restart, whenIdle }

    /// Tolerant: a wrong-typed flag reads as missing.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        restart = (try? container.decodeIfPresent(Bool.self, forKey: .restart)) ?? nil
        whenIdle = (try? container.decodeIfPresent(Bool.self, forKey: .whenIdle)) ?? nil
    }
}

/// The `daemon.stopping` notice: a requested shutdown is about to run. Carries no state; local connections only. Added in 36.
public struct DaemonStopping: Codable, Hashable, Sendable {
    public var restart: Bool

    public init(restart: Bool) {
        self.restart = restart
    }
}
