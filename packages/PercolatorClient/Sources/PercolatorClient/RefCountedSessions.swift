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
extension CommitDiffSource: FollowingSession {}
extension AgentSession: FollowingSession {}
extension FilesSession: FollowingSession {}
extension PortsSession: FollowingSession {}
extension SimulatorSession: FollowingSession {}
extension BrowserTabModel: FollowingSession {}
extension PanelTabModel: FollowingSession {}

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
    ///
    /// `showing` (a view body, ADR 0016): the use is taken at once, but a warm session is told it is shown (which
    /// publishes what it held back, observed state) only in its work, and only if the use is still held then. A new
    /// session needs none: making and starting one only spawns its task.
    public func acquire(_ key: Key, showing schedule: ((@escaping @MainActor () -> Void) -> Void)? = nil) -> Session {
        guard var entry = entries[key] else {
            let session = make(key)
            entries[key] = Entry(session: session, count: 1)
            session.start(after: stopping[key])
            return session
        }
        entry.count += 1
        entries[key] = entry
        let session = entry.session
        if entry.count == 1 {
            warm.removeAll { $0 == key }
            if let schedule {
                schedule { [weak self] in
                    guard let self, let current = entries[key], current.session === session, current.count > 0 else { return }
                    session.setShown(true)
                }
            } else {
                session.setShown(true)
            }
        }
        return session
    }

    /// The running (held or warm) session for the key, without taking a use.
    public func existing(_ key: Key) -> Session? { entries[key]?.session }

    /// A view holds the key's session (a warm one is held by none).
    public func isHeld(_ key: Key) -> Bool { useCount(of: key) > 0 }

    /// Drops one use; the last one stops the session, or keeps it warm: in place of the oldest warm one when there is no
    /// room, or (`evicting` false) only where there is.
    public func release(_ key: Key, evicting: Bool = true) {
        guard var entry = entries[key], entry.count > 0 else { return }
        entry.count -= 1
        guard entry.count == 0 else {
            entries[key] = entry
            return
        }
        guard warmCapacity > 0, evicting || warm.count < warmCapacity else {
            stop(key, entry.session)
            return
        }
        entries[key] = entry
        warm.append(key)
        entry.session.setShown(false)
        while warm.count > warmCapacity { evict(warm.removeFirst()) }
    }

    /// Stops every warm session (the host stopped): none is shown, so none should keep following.
    public func stopWarm() {
        let keys = warm
        warm.removeAll()
        for key in keys { evict(key) }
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

public typealias DiffSessionRegistry = RefCountedSessions<DiffSessionKey, DiffSession>

extension RefCountedSessions where Key == DiffSessionKey, Session == DiffSession {
    /// Sessions that follow `store`'s current connection, each holding its session's topic while it runs (#226).
    public convenience init(store: DaemonStore) {
        self.init { key in
            DiffSession(session: key.session, scope: key.scope, source: { store.client }, topic: SessionTopic(store, session: key.session))
        }
    }
}

public typealias CommitDiffRegistry = RefCountedSessions<CommitDiffKey, CommitDiffSource>

extension RefCountedSessions where Key == CommitDiffKey, Session == CommitDiffSource {
    /// One commit's diff per key, fetched from `store`'s current connection while its topic is held (#1154). A few stay
    /// warm, so flipping between commits in the menu doesn't fetch them again.
    public convenience init(store: DaemonStore) {
        self.init(warmCapacity: 4) { key in
            CommitDiffSource(session: key.session, sha: key.sha, source: { store.client }, topic: SessionTopic(store, session: key.session))
        }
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
            AgentSession(
                agent: agent, source: { store.client }, topic: SessionTopic(store, session: { store.sessionID(forAgent: agent) }),
                checkLink: { await store.checkLink() }, startingPrompts: store.startingPrompts)
        }
    }
}

public typealias PanelTabModelRegistry = RefCountedSessions<PanelTabKey, PanelTabModel>

extension RefCountedSessions where Key == PanelTabKey, Session == PanelTabModel {
    /// One model per panel tab over `store` (#1419), holding its session's topic while it runs. A few stay warm: going back
    /// to a panel tab keeps its selection, collapsed sections and tree without a loading state.
    /// `loading`: told which tabs load (#1539).
    public convenience init(store: DaemonStore, loading: PanelLoadingTabs? = nil) {
        self.init(warmCapacity: 4) { key in
            PanelTabModel(
                key: key, source: store, topic: SessionTopic(store, session: key.session), reportLoading: loading?.reporter(for: key))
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
