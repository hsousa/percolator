import PercolatorProtocol

/// What a daemon said when it refused this client over `ProtocolVersion`.
public struct MismatchInfo: Hashable, Sendable {
    /// The daemon's text.
    public var message: String
    /// The daemon's version and live work; nil from a daemon before protocol 26.
    public var details: VersionMismatch?

    public init(message: String, details: VersionMismatch?) {
        self.message = message
        self.details = details
    }
}

/// Whether a mismatched local daemon may be replaced without asking: replacing it kills its terminals and agents.
public enum DaemonReplacePolicy {
    /// True only when the daemon reported 0 running terminals, 0 busy agents and an older protocol. An unknown count
    /// (a daemon before 26, a remote listener) is not zero, and a newer daemon is never downgraded on its own.
    public static func mayReplaceAutomatically(_ details: VersionMismatch?, appProtocol: Int = ProtocolVersion.current) -> Bool {
        guard let details, details.runningTerminals == 0, details.busyAgents == 0 else { return false }
        return details.protocolVersion < appProtocol
    }
}
