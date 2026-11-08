import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreTopicTests {
    static let project = Fixtures.project()
    static let main = Fixtures.session("main", in: project)
    static let other = Fixtures.session("other", in: project, created: 1)

    private func subs(_ link: ScriptedLink) -> [Request] {
        link.requests.filter {
            switch $0 {
            case .sub, .unsub: true
            default: false
            }
        }
    }

    private func connected(_ link: ScriptedLink, gate: SleepGate = SleepGate(), connector: ScriptedConnector = ScriptedConnector()) async -> DaemonStore {
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return store
    }

    @Test(.timeLimit(.minutes(1)))
    func followSendsSubOnTheFirstFollowOnly() async {
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.main]))
        let store = await connected(link)
        await store.followSession(Self.main.id)
        await store.followSession(Self.main.id)
        #expect(subs(link) == [.sub(.session(Self.main.id))])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func unfollowSendsUnsubOnlyWhenTheLastFollowerLeaves() async {
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.main]))
        let store = await connected(link)
        await store.followSession(Self.main.id)
        await store.followSession(Self.main.id)
        await store.unfollowSession(Self.main.id)
        #expect(subs(link) == [.sub(.session(Self.main.id))])
        await store.unfollowSession(Self.main.id)
        #expect(subs(link) == [.sub(.session(Self.main.id)), .unsub(.session(Self.main.id))])
        // An unbalanced extra unfollow is a no-op.
        await store.unfollowSession(Self.main.id)
        #expect(subs(link).count == 2)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func heldTopicsAreResentOnReconnectBeforeTheLinkIsExposed() async {
        let first = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.main, Self.other]))
        let linkWasNil = Mutex<[Bool]>([])
        let box = Mutex<DaemonStore?>(nil)
        let second = ScriptedLink(
            welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.main, Self.other], seq: 4),
            beforeAnswering: { request in
                guard case .sub = request, let store = box.withLock({ $0 }) else { return }
                let isNil = await MainActor.run { store.link == nil }
                linkWasNil.withLock { $0.append(isNil) }
            }
        )
        let connector = ScriptedConnector()
        let gate = SleepGate()
        let store = await connected(first, gate: gate, connector: connector)
        box.withLock { $0 = store }
        await store.followSession(Self.main.id)
        await store.followSession(Self.other.id)
        connector.enqueue(second)
        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") && store.lastSeq == 4 }
        let sent = subs(second)
        #expect(sent.count == 2)
        #expect(sent.contains(.sub(.session(Self.main.id))))
        #expect(sent.contains(.sub(.session(Self.other.id))))
        // Both went out while the store had not yet adopted the new link.
        #expect(linkWasNil.withLock { $0 } == [true, true])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func unfollowedTopicsAreNotResent() async {
        let first = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.main, Self.other]))
        let second = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.main, Self.other], seq: 4))
        let connector = ScriptedConnector()
        let gate = SleepGate()
        let store = await connected(first, gate: gate, connector: connector)
        await store.followSession(Self.main.id)
        await store.followSession(Self.other.id)
        await store.unfollowSession(Self.main.id)
        connector.enqueue(second)
        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") && store.lastSeq == 4 }
        #expect(subs(second) == [.sub(.session(Self.other.id))])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func followWhileDisconnectedIsHeldAndSentOnConnect() async {
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.main]))
        let connector = ScriptedConnector()
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        await store.followSession(Self.main.id) // no link yet: must neither throw nor hang
        connector.enqueue(link)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        #expect(subs(link) == [.sub(.session(Self.main.id))])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedResendClosesTheLinkAndReconnects() async {
        let bad = ScriptedLink(
            welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.main]),
            responder: { request in
                if case .sub = request { .failure(ProtocolError(code: .internalError, message: "no")) } else { .accepted }
            }
        )
        let good = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.main], seq: 7))
        let connector = ScriptedConnector()
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        await store.followSession(Self.main.id)
        connector.enqueue(bad)
        connector.enqueue(good)
        store.start()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        #expect(bad.closed)
        #expect(store.link == nil)
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") && store.lastSeq == 7 }
        #expect(subs(good) == [.sub(.session(Self.main.id))])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func followsAndUnfollowsDuringTheResendAreSentOnThatLink() async {
        let first = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.main, Self.other]))
        let box = Mutex<DaemonStore?>(nil)
        let once = Mutex(true)
        let second = ScriptedLink(
            welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.main, Self.other], seq: 4),
            beforeAnswering: { request in
                guard case .sub = request, once.withLock({ let was = $0; $0 = false; return was }),
                      let store = box.withLock({ $0 }) else { return }
                // The link isn't exposed yet: these must still reach it.
                await store.followSession(Self.other.id)
                await store.unfollowSession(Self.main.id)
            }
        )
        let connector = ScriptedConnector()
        let gate = SleepGate()
        let store = await connected(first, gate: gate, connector: connector)
        box.withLock { $0 = store }
        await store.followSession(Self.main.id)
        connector.enqueue(second)
        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") && store.lastSeq == 4 }
        #expect(subs(second) == [.sub(.session(Self.main.id)), .sub(.session(Self.other.id)), .unsub(.session(Self.main.id))])
        await store.stop()
    }
}
