import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// The store's side of joining a session's topic before a stream subscribes (#226): every topic change for a session is
/// sent in order, and a follow returns only once the `sub` it depends on was answered.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreTopicJoinTests {
    static let project = Fixtures.project()
    static let main = Fixtures.session("main", in: project)
    static let other = Fixtures.session("other", in: project, created: 1)

    private func topicRequests(_ link: ScriptedLink) -> [Request] {
        link.requests.filter {
            switch $0 {
            case .sub, .unsub: true
            default: false
            }
        }
    }

    /// A link whose first `sub` waits for `hold` before it is answered.
    private func heldLink(_ hold: Hold) -> ScriptedLink {
        let once = Mutex(true)
        return ScriptedLink(
            welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.main, Self.other]),
            beforeAnswering: { request in
                guard case .sub = request, once.withLock({ let was = $0; $0 = false; return was }) else { return }
                await hold.arrive()
            }
        )
    }

    private func connected(_ link: ScriptedLink, joinsTopics: Bool = true) async -> DaemonStore {
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper, joinsTopics: joinsTopics)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return store
    }

    @Test(.timeLimit(.minutes(1)))
    func everyFollowerWaitsForTheFirstSubsAnswer() async {
        let hold = Hold()
        let link = heldLink(hold)
        let store = await connected(link)
        let done = Mutex(0)
        let first = Task { await store.followSession(Self.main.id); done.withLock { $0 += 1 } }
        await hold.arrived()
        let second = Task { await store.followSession(Self.main.id); done.withLock { $0 += 1 } }
        // The second follower must not go on to subscribe while the daemon hasn't answered the `sub` yet.
        for _ in 0 ..< 20 { await Task.yield() }
        #expect(done.withLock { $0 } == 0)
        hold.release()
        await first.value
        await second.value
        #expect(topicRequests(link) == [.sub(.session(Self.main.id))])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnfollowDuringThePendingSubIsSentAfterItsAnswer() async {
        let hold = Hold()
        let link = heldLink(hold)
        let store = await connected(link)
        let follow = Task { await store.followSession(Self.main.id) }
        await hold.arrived()
        let unfollow = Task { await store.unfollowSession(Self.main.id) }
        for _ in 0 ..< 20 { await Task.yield() }
        #expect(topicRequests(link) == [.sub(.session(Self.main.id))])
        hold.release()
        await follow.value
        await unfollow.value
        #expect(topicRequests(link) == [.sub(.session(Self.main.id)), .unsub(.session(Self.main.id))])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aFollowRightAfterTheLastUnfollowJoinsAgainInOrder() async {
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.main]))
        let store = await connected(link)
        await store.followSession(Self.main.id)
        let leave = Task { await store.unfollowSession(Self.main.id) }
        let join = Task { await store.followSession(Self.main.id) }
        await leave.value
        await join.value
        #expect(topicRequests(link) == [.sub(.session(Self.main.id)), .unsub(.session(Self.main.id)), .sub(.session(Self.main.id))])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func rejoinSendsSubAgainOnlyForAHeldTopic() async {
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.main, Self.other]))
        let store = await connected(link)
        await store.followSession(Self.main.id)
        await store.rejoinSession(Self.main.id)
        await store.rejoinSession(Self.other.id)
        #expect(topicRequests(link) == [.sub(.session(Self.main.id)), .sub(.session(Self.main.id))])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusedSubIsNoErrorAndTheTopicStaysHeld() async {
        let link = ScriptedLink(
            welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.main]),
            responder: { request in
                if case .sub = request { .failure(ProtocolError(code: .internalError, message: "no")) } else { .accepted }
            }
        )
        let store = await connected(link)
        await store.followSession(Self.main.id)
        await store.unfollowSession(Self.main.id)
        // Still counted as held: the last unfollow sends `unsub`.
        #expect(topicRequests(link) == [.sub(.session(Self.main.id)), .unsub(.session(Self.main.id))])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aStoreThatJoinsNoTopicsSendsNothingButStillCounts() async {
        let first = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.main]))
        let second = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.main], seq: 4))
        let connector = ScriptedConnector()
        let gate = SleepGate()
        connector.enqueue(first)
        let store = DaemonStore(connector: connector, sleep: gate.sleeper, joinsTopics: false)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        await store.followSession(Self.main.id)
        await store.followSession(Self.main.id)
        await store.rejoinSession(Self.main.id)
        await store.unfollowSession(Self.main.id)
        connector.enqueue(second)
        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") && store.lastSeq == 4 }
        await store.unfollowSession(Self.main.id)
        #expect(topicRequests(first).isEmpty)
        #expect(topicRequests(second).isEmpty)
        await store.stop()
    }

    @Test func agentsAndTerminalsResolveToTheirSessionFromTheMirror() async {
        var session = Self.main
        let terminal = TerminalInfo(
            id: TerminalID(host: Fixtures.host, local: "t1"), name: "zsh", command: nil, cwd: "/", createdAt: Date(timeIntervalSince1970: 0)
        )
        session.terminals = [terminal]
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [session, Self.other]))
        let store = await connected(link)
        #expect(store.sessionID(forAgent: AgentID(host: Fixtures.host, local: "a-main")) == Self.main.id)
        #expect(store.sessionID(forTerminal: terminal.id) == Self.main.id)
        #expect(store.sessionID(forAgent: AgentID(host: Fixtures.host, local: "ghost")) == nil)
        await store.stop()
    }
}
