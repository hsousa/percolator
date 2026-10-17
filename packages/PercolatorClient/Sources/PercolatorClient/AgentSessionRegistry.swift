import PercolatorProtocol

/// One `AgentSession` per agent, shared by every view showing it (two windows on the same agent). A connection holds one
/// subscription per agent, so separate sessions would replace each other's. Reference-counted: the first `acquire`
/// starts the session, the last `release` stops it and unsubscribes.
@MainActor
public final class AgentSessionRegistry {
    private struct Entry {
        let session: AgentSession
        var count: Int
    }

    private let makeSession: @MainActor (AgentID) -> AgentSession
    private var entries: [AgentID: Entry] = [:]
    /// Teardowns still unsubscribing; a new session for the same agent subscribes only after its predecessor's finishes.
    private var stopping: [AgentID: Task<Void, Never>] = [:]

    public init(makeSession: @escaping @MainActor (AgentID) -> AgentSession) {
        self.makeSession = makeSession
    }

    /// Sessions that follow `store`'s current connection.
    public convenience init(store: DaemonStore) {
        self.init { AgentSession(agent: $0, source: { store.client }) }
    }

    /// The agent's shared session, started on first use. Balance every call with `release`.
    public func acquire(_ agent: AgentID) -> AgentSession {
        if var entry = entries[agent] {
            entry.count += 1
            entries[agent] = entry
            return entry.session
        }
        let session = makeSession(agent)
        entries[agent] = Entry(session: session, count: 1)
        session.start(after: stopping[agent])
        return session
    }

    /// Drops one use; the last one stops the session and unsubscribes.
    public func release(_ agent: AgentID) {
        guard var entry = entries[agent] else { return }
        entry.count -= 1
        guard entry.count == 0 else {
            entries[agent] = entry
            return
        }
        entries[agent] = nil
        let previous = stopping[agent]
        let session = entry.session
        let teardown = Task { @MainActor in
            await previous?.value
            await session.stop()
        }
        stopping[agent] = teardown
        Task { @MainActor [weak self] in
            await teardown.value
            if self?.stopping[agent] == teardown { self?.stopping[agent] = nil }
        }
    }

    /// The number of views holding `agent`'s session (for tests).
    func useCount(of agent: AgentID) -> Int { entries[agent]?.count ?? 0 }

    /// Waits for every teardown in flight (for tests).
    func settle() async {
        for task in stopping.values { await task.value }
    }
}
