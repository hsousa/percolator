import PercolatorProtocol

/// A session object that follows a daemon stream: started once, stopped once. `start(after:)` waits for a predecessor's
/// teardown so its unsubscribe can't cancel this session's subscription.
@MainActor
public protocol FollowingSession: AnyObject {
    func start(after previous: Task<Void, Never>?)
    func stop() async
}

extension DiffSession: FollowingSession {}

/// One session object per key, shared by every view showing it (two windows on one session): a connection holds one stream
/// per key, so separate objects would replace each other's subscription. Reference-counted like `AgentSessionRegistry`: the
/// first `acquire` starts the session, the last `release` stops it, and a new session for the same key starts only after its
/// predecessor's teardown has finished.
@MainActor
public final class RefCountedSessions<Key: Hashable & Sendable, Session: FollowingSession> {
    private struct Entry {
        let session: Session
        var count: Int
    }

    private let make: @MainActor (Key) -> Session
    private var entries: [Key: Entry] = [:]
    private var stopping: [Key: Task<Void, Never>] = [:]

    public init(make: @escaping @MainActor (Key) -> Session) {
        self.make = make
    }

    /// The key's shared session, started on first use. Balance every call with `release`.
    public func acquire(_ key: Key) -> Session {
        if var entry = entries[key] {
            entry.count += 1
            entries[key] = entry
            return entry.session
        }
        let session = make(key)
        entries[key] = Entry(session: session, count: 1)
        session.start(after: stopping[key])
        return session
    }

    /// Drops one use; the last one stops the session.
    public func release(_ key: Key) {
        guard var entry = entries[key] else { return }
        entry.count -= 1
        guard entry.count == 0 else {
            entries[key] = entry
            return
        }
        entries[key] = nil
        let previous = stopping[key]
        let session = entry.session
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
}

public typealias DiffSessionRegistry = RefCountedSessions<SessionID, DiffSession>

extension RefCountedSessions where Key == SessionID, Session == DiffSession {
    /// Sessions that follow `store`'s current connection.
    public convenience init(store: DaemonStore) {
        self.init { DiffSession(session: $0, source: { store.client }) }
    }
}
