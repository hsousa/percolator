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

    /// The restart the daemon waits to make once its agents are idle (#494); nil when none, or from a daemon before 87.
    public var drain: DaemonDrain? { details?.drain }
}

/// Whether a mismatched local daemon may be replaced without asking: replacing it kills its terminals and agents.
public enum DaemonReplacePolicy {
    /// True only when the daemon reported 0 running terminals, 0 busy agents, no background task (#1253; a daemon before
    /// 173 reports none) and an older protocol. An unknown count (a daemon before 26, a remote listener) is not zero, and
    /// a newer daemon is never downgraded on its own.
    /// A daemon whose drain found its agents idle (#494) is replaced too: the person (or the policy) already chose to
    /// restart it, and it restarts its own job, which may run another copy's binary.
    public static func mayReplaceAutomatically(_ details: VersionMismatch?, appProtocol: Int = ProtocolVersion.current) -> Bool {
        guard let details, details.protocolVersion < appProtocol else { return false }
        if details.drain?.isIdle == true { return true }
        return details.runningTerminals == 0 && details.busyAgents == 0 && (details.backgroundTasks ?? 0) == 0
    }

    /// Whether to ask an older daemon, without asking the person, to restart once its agents are idle (#494, ADR 0005):
    /// nothing is lost, so only running terminals (which restart with it) make the person decide. Never a newer daemon,
    /// one that predates drains, or one that can't report its terminals.
    public static func mayRequestDrainAutomatically(_ details: VersionMismatch?, appProtocol: Int = ProtocolVersion.current) -> Bool {
        guard let details, details.runningTerminals == 0 else { return false }
        return canRequestDrain(details, appProtocol: appProtocol)
    }

    /// Whether the person can ask this mismatched daemon to restart once idle: an older daemon that drains.
    public static func canRequestDrain(_ details: VersionMismatch?, appProtocol: Int = ProtocolVersion.current) -> Bool {
        guard let details else { return false }
        return details.protocolVersion >= DaemonDrain.firstProtocol && details.protocolVersion < appProtocol
    }
}
