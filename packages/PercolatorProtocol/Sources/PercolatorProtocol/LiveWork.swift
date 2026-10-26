/// What a daemon restart would interrupt: the daemon reports it in a version mismatch, and the Mac app counts it the
/// same way for its Restart Daemon confirmation.
public struct LiveWork: Equatable, Sendable {
    public var runningTerminals: Int
    public var busyAgents: Int

    public init(runningTerminals: Int, busyAgents: Int) {
        self.runningTerminals = runningTerminals
        self.busyAgents = busyAgents
    }

    /// Terminals with state .running and agents with turn != nil, in sessions that aren't archived.
    public static func count(in sessions: [Session]) -> LiveWork {
        let live = sessions.filter { $0.status != .archived }
        return LiveWork(
            runningTerminals: live.reduce(0) { $0 + $1.terminals.count { $0.state == .running } },
            busyAgents: live.reduce(0) { $0 + $1.agents.count { $0.turn != nil } }
        )
    }

    public static func count(in snapshot: Snapshot) -> LiveWork { count(in: snapshot.sessions) }
}
