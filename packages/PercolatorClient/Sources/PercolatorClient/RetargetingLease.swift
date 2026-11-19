/// One view's use of a registry's session that follows the key the view shows (ADR 0016: a kept agent tab shown
/// another agent). `session(for:from:)` runs from a body: it takes the new key's use in that pass, so the first frame
/// shows the new session, and leaves what would change observed state (a warm session shown again publishes; a release
/// may stop a session and drop what is kept beside it) to `schedule`, the next main-actor turn in the app.
/// A plain class kept in `@State`: it never invalidates a view. Releases go to the registry the use came from.
@MainActor
public final class RetargetingLease<Key: Hashable & Sendable, Session: FollowingSession> {
    public typealias Schedule = @MainActor (@escaping @MainActor () -> Void) -> Void

    private struct Use {
        let key: Key
        let session: Session
        let registry: RefCountedSessions<Key, Session>
    }

    private let schedule: Schedule
    /// The use last taken; kept after `release` (`held` false) so the view still has its session.
    private var last: Use?
    private var held = false

    public init(schedule: @escaping Schedule = { work in Task { @MainActor in work() } }) {
        self.schedule = schedule
    }

    /// The key last shown, held or not.
    public var key: Key? { last?.key }
    /// The session last shown: kept after `release`, so a view still drawing it has one.
    public var shown: Session? { last?.session }
    /// A use is held.
    public var isHeld: Bool { held }

    /// The key's session from `registry`, taking its use when the key (or the registry) changed or the lease was
    /// released; the previous use is released in `schedule`'s work.
    public func session(for key: Key, from registry: RefCountedSessions<Key, Session>) -> Session {
        if held, let last, last.key == key, last.registry === registry { return last.session }
        let previous = held ? last : nil
        let session = registry.acquire(key, showing: schedule)
        last = Use(key: key, session: session, registry: registry)
        held = true
        if let previous { schedule { previous.registry.release(previous.key) } }
        return session
    }

    /// Takes the shown key's use again after a `release` (a view shown again without a new body pass); none shown or
    /// still held: nothing.
    public func reacquire(from registry: RefCountedSessions<Key, Session>) {
        guard !held, let key = last?.key else { return }
        _ = session(for: key, from: registry)
    }

    /// A body pass after the view's last disappear may have taken a use no `release` will drop.
    isolated deinit { release() }

    /// Drops the held use at once (the view is gone; not from a body).
    public func release() {
        guard held, let last else { return }
        held = false
        last.registry.release(last.key)
    }
}
