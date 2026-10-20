import PercolatorClient
import PercolatorProtocol

/// A shared session acquired from one registry, remembering that registry. A tab keeps its lease in `@State`, which
/// outlives a `HostScope` swap (a remote's URL changed, the shown host was removed), so releasing must go to the
/// registry the session came from, never to whatever `host` the view has by then.
@MainActor
struct SessionLease<Session> {
    let session: Session
    private let onRelease: @MainActor () -> Void

    init(session: Session, release: @escaping @MainActor () -> Void) {
        self.session = session
        onRelease = release
    }

    func release() { onRelease() }
}

extension SessionLease where Session: FollowingSession {
    static func acquire<Key: Hashable & Sendable>(
        _ key: Key, from registry: RefCountedSessions<Key, Session>
    ) -> SessionLease<Session> {
        SessionLease(session: registry.acquire(key), release: { registry.release(key) })
    }
}

extension SessionLease where Session == AgentSession {
    static func acquire(_ key: AgentID, from registry: AgentSessionRegistry) -> SessionLease<AgentSession> {
        SessionLease(session: registry.acquire(key), release: { registry.release(key) })
    }
}
