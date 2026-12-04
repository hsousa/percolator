/// What a daemon restart would interrupt: the daemon reports it in a version mismatch, and the Mac app counts it the
/// same way for its Restart Daemon confirmation. Counts what the daemon's drain waits for (#1253), plus terminals.
public struct LiveWork: Equatable, Sendable {
    public var runningTerminals: Int
    public var busyAgents: Int
    /// Background tasks (commands, subagents) still running, summed over agents (`Agent.runningTasks`), with or without
    /// a turn.
    public var backgroundTasks: Int

    public init(runningTerminals: Int, busyAgents: Int, backgroundTasks: Int = 0) {
        self.runningTerminals = runningTerminals
        self.busyAgents = busyAgents
        self.backgroundTasks = backgroundTasks
    }

    /// Nothing a stop would interrupt.
    public var isIdle: Bool { runningTerminals == 0 && busyAgents == 0 && backgroundTasks == 0 }

    /// Terminals with state .running, agents with turn != nil and their running background tasks, in sessions that
    /// aren't archived.
    public static func count(in sessions: [Session]) -> LiveWork {
        let live = sessions.filter { $0.status != .archived }
        return LiveWork(
            runningTerminals: live.reduce(0) { $0 + $1.terminals.count { $0.state == .running } },
            busyAgents: live.reduce(0) { $0 + $1.agents.count { $0.turn != nil } },
            backgroundTasks: live.reduce(0) { $0 + $1.agents.reduce(0) { $0 + max($1.runningTasks ?? 0, 0) } }
        )
    }

    public static func count(in snapshot: Snapshot) -> LiveWork { count(in: snapshot.sessions) }
}
