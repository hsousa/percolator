import PercolatorProtocol

/// A session object that follows a daemon stream: started once, stopped once. `start(after:)` waits for a predecessor's
/// teardown so its unsubscribe can't cancel this session's subscription.
@MainActor
public protocol FollowingSession: AnyObject {
    func start(after previous: Task<Void, Never>?)
    func stop() async
    /// False while the session is warm with no view, true once a view takes it again (#637). Default: ignored.
    func setShown(_ shown: Bool)
}

extension FollowingSession {
    public func setShown(_ shown: Bool) {}
}

extension DiffSession: FollowingSession {}
extension AgentSession: FollowingSession {}
extension FilesSession: FollowingSession {}
extension PortsSession: FollowingSession {}
extension SimulatorSession: FollowingSession {}
extension BrowserTabModel: FollowingSession {}

/// One session object per key, shared by every view showing it (two windows on one session): a connection holds one stream
/// per key, so separate objects would replace each other's subscription. Reference-counted: the first `acquire` starts the
/// session, the last `release` stops it, and a new session for the same key starts only after its predecessor's teardown
/// has finished.
///
/// With a `warmCapacity`, the last `release` keeps the session running instead (the most recently released ones, up to the
/// capacity), so showing the key again finds its state already loaded rather than starting over: switching between a few
/// sessions shows no loading state. The oldest warm session beyond the capacity is stopped.
@MainActor
public final class RefCountedSessions<Key: Hashable & Sendable, Session: FollowingSession> {
    private struct Entry {
        let session: Session
        var count: Int
    }

    private let make: @MainActor (Key) -> Session
    private var entries: [Key: Entry] = [:]
    private var stopping: [Key: Task<Void, Never>] = [:]
    private let warmCapacity: Int
    /// Keys with no views still running, least recently released first.
    private var warm: [Key] = []

    public init(warmCapacity: Int = 0, make: @escaping @MainActor (Key) -> Session) {
        self.warmCapacity = max(0, warmCapacity)
        self.make = make
    }

    /// The key's shared session, started on first use. Balance every call with `release`.
    public func acquire(_ key: Key) -> Session {
        if var entry = entries[key] {
            entry.count += 1
            entries[key] = entry
            if entry.count == 1 {
                warm.removeAll { $0 == key }
                entry.session.setShown(true)
            }
            return entry.session
        }
        let session = make(key)
        entries[key] = Entry(session: session, count: 1)
        session.start(after: stopping[key])
        return session
    }

    /// The running (held or warm) session for the key, without taking a use.
    public func existing(_ key: Key) -> Session? { entries[key]?.session }

    /// Drops one use; the last one stops the session.
    public func release(_ key: Key) {
        guard var entry = entries[key], entry.count > 0 else { return }
        entry.count -= 1
        guard entry.count == 0 else {
            entries[key] = entry
            return
        }
        guard warmCapacity > 0 else {
            stop(key, entry.session)
            return
        }
        entries[key] = entry
        warm.append(key)
        entry.session.setShown(false)
        while warm.count > warmCapacity { evict(warm.removeFirst()) }
    }

    private func evict(_ key: Key) {
        guard let entry = entries.removeValue(forKey: key) else { return }
        stop(key, entry.session)
    }

    /// Told each key whose session stops (its last release with no warm room, or evicted from warm), when it stops: what
    /// the app keeps beside a session goes with it (PercolatorUI transcript layouts, #732).
    public var onStopped: (@MainActor (Key) -> Void)?

    private func stop(_ key: Key, _ session: Session) {
        entries[key] = nil
        onStopped?(key)
        let previous = stopping[key]
        let teardown = Task { @MainActor in
            await previous?.value
            await session.stop()
        }
        stopping[key] = teardown
        Task { @MainActor [weak self] in
            await teardown.value
            if self?.stopping[key] == teardown { self?.stopping[key] = nil }
        }
    }

    /// The number of views holding the key's session (for tests).
    func useCount(of key: Key) -> Int { entries[key]?.count ?? 0 }

    /// The keys kept running with no view, oldest first (for tests).
    var warmKeys: [Key] { warm }

    /// Waits for every teardown in flight (for tests).
    func settle() async {
        for task in stopping.values { await task.value }
    }
}

public typealias DiffSessionRegistry = RefCountedSessions<SessionID, DiffSession>

extension RefCountedSessions where Key == SessionID, Session == DiffSession {
    /// Sessions that follow `store`'s current connection, each holding its session's topic while it runs (#226).
    public convenience init(store: DaemonStore) {
        self.init { DiffSession(session: $0, source: { store.client }, topic: SessionTopic(store, session: $0)) }
    }
}

public typealias FilesSessionRegistry = RefCountedSessions<SessionID, FilesSession>

extension RefCountedSessions where Key == SessionID, Session == FilesSession {
    /// Sessions that follow `store`'s current connection, each holding its session's topic while it runs (#226).
    public convenience init(store: DaemonStore) {
        self.init { FilesSession(session: $0, source: { store.client }, topic: SessionTopic(store, session: $0)) }
    }
}

public typealias PortsSessionRegistry = RefCountedSessions<SessionID, PortsSession>

extension RefCountedSessions where Key == SessionID, Session == PortsSession {
    /// Sessions that follow `store`'s current connection, each holding its session's topic while it runs (#226).
    public convenience init(store: DaemonStore) {
        self.init { PortsSession(session: $0, source: { store.client }, topic: SessionTopic(store, session: $0)) }
    }
}

public typealias SimulatorSessionRegistry = RefCountedSessions<SimulatorKey, SimulatorSession>

extension RefCountedSessions where Key == SimulatorKey, Session == SimulatorSession {
    /// Sessions that follow `store`'s current connection, each holding its session's topic while it runs (#226). No warm
    /// capacity: a released device detaches at once.
    public convenience init(store: DaemonStore) {
        self.init { key in SimulatorSession(key: key, source: { store.client }, topic: SessionTopic(store, session: key.session)) }
    }
}

public typealias AgentSessionRegistry = RefCountedSessions<AgentID, AgentSession>

extension RefCountedSessions where Key == AgentID, Session == AgentSession {
    /// Sessions that follow `store`'s current connection, each holding its session's topic while it runs (#226).
    public convenience init(store: DaemonStore, warmCapacity: Int = 0) {
        self.init(warmCapacity: warmCapacity) { agent in
            AgentSession(agent: agent, source: { store.client }, topic: SessionTopic(store, session: { store.sessionID(forAgent: agent) }))
        }
    }
}

public typealias BrowserTabModelRegistry = RefCountedSessions<BrowserTabKey, BrowserTabModel>

extension RefCountedSessions where Key == BrowserTabKey, Session == BrowserTabModel {
    /// One model per tab over `store` (#323), each holding its session's topic while it runs. No warm capacity: a tab
    /// shown nowhere stops at once (the host tab stays the daemon's).
    public convenience init(store: DaemonStore) {
        self.init { key in BrowserTabModel(key: key, source: store, topic: SessionTopic(store, session: key.session)) }
    }
}
