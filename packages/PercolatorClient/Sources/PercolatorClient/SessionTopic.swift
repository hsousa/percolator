import PercolatorProtocol

/// Where a per-session model joins its session's topic (`DaemonStore`; tests script their own). A remote daemon admits a
/// session's agent, terminal, diff and files streams only on a connection that sent `sub session:<id>` (#156, #226).
@MainActor
public protocol SessionTopics: AnyObject {
    /// Takes one hold on the session's topic; returns once the `sub` this hold depends on was answered (or there is no
    /// connection to send it on: the next connect sends it before any stream can subscribe).
    func followSession(_ session: SessionID) async
    /// Drops one hold; the last one sends `unsub`.
    func unfollowSession(_ session: SessionID) async
    /// Sends `sub` again for a held topic (the daemon answered a stream with `notSubscribed`); returns once answered.
    func rejoinSession(_ session: SessionID) async
}

/// What a model needs to hold its session's topic: where (`topics`) and which session (`session`, asked again until it
/// resolves: an agent or terminal is found in the store's mirror, which may not know it yet).
@MainActor
public struct SessionTopic {
    let topics: any SessionTopics
    let session: @MainActor () -> SessionID?

    public init(_ topics: any SessionTopics, session: @escaping @MainActor () -> SessionID?) {
        self.topics = topics
        self.session = session
    }

    public init(_ topics: any SessionTopics, session: SessionID) {
        self.init(topics, session: { session })
    }
}

/// One model's hold on its session's topic, from its first subscribe until it stops. Without a `SessionTopic` (tests,
/// a caller that joins by hand) every call is a no-op.
@MainActor
final class TopicHold {
    private let topic: SessionTopic?
    /// The session this model holds, once joined.
    private(set) var held: SessionID?

    init(_ topic: SessionTopic?) { self.topic = topic }

    /// Before each subscribe: joins unless already held. An unresolvable session joins nothing (tried again next time).
    func join() async {
        guard let topic, held == nil, let session = topic.session() else { return }
        // Recorded before the wait, so a stop during it still leaves.
        held = session
        await topic.topics.followSession(session)
    }

    /// After a `notSubscribed`: the daemon has no topic for this connection (a `sub` that failed, or a session that
    /// only now resolves).
    func rejoin() async {
        guard let topic else { return }
        if let held {
            await topic.topics.rejoinSession(held)
        } else {
            await join()
        }
    }

    /// On stop, after the stream's own unsubscribe.
    func leave() async {
        guard let topic, let session = held else { return }
        held = nil
        await topic.topics.unfollowSession(session)
    }
}
