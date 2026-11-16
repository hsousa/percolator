import Foundation
import Observation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// #630: an agent's context usage comes as `agent.context`; `context(ofAgent:)` follows it and the session's own
/// upserts, and wakes no session reader.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreAgentContextTests {
    private final class Changes: Sendable {
        let count = Mutex(0)
        var value: Int { count.withLock { $0 } }
    }

    private func track(_ read: @MainActor () -> Void) -> Changes {
        let changes = Changes()
        withObservationTracking { read() } onChange: { changes.count.withLock { $0 += 1 } }
        return changes
    }

    nonisolated static let demo = Fixtures.project("demo")
    nonisolated static let seeded: Session = {
        var session = Fixtures.session("main", in: demo)
        session.agents[0].context = ContextUsage(usedTokens: 10, windowTokens: 100)
        return session
    }()
    nonisolated static let other = Fixtures.session("other", in: demo)
    nonisolated static var agent: AgentID { seeded.agents[0].id }

    private func make() async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.demo], sessions: [Self.seeded, Self.other], seq: 1))
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    private func emit(_ link: ScriptedLink, _ store: DaemonStore, _ seq: UInt64, _ event: Event) async {
        link.emit(seq, event)
        await waitUntil { store.lastSeq == seq }
    }

    @Test func theWelcomeSeedsItAndTheEventMovesItWithoutWakingSessionReaders() async {
        let (store, link) = await make()
        #expect(store.context(ofAgent: Self.agent) == ContextUsage(usedTokens: 10, windowTokens: 100))
        #expect(store.context(ofAgent: Self.other.agents[0].id) == nil)

        let sessionReader = track { _ = store.session(Self.seeded.id) }
        let sessionsReader = track { _ = store.sessionsByID }
        let sidebarReader = track { _ = store.sidebarSessions }
        let otherAgent = track { _ = store.context(ofAgent: Self.other.agents[0].id) }
        let contextReader = track { _ = store.context(ofAgent: Self.agent) }
        let usage = ContextUsage(usedTokens: 50, windowTokens: 100)
        await emit(link, store, 2, .agentContext(AgentContext(sessionID: Self.seeded.id, agentID: Self.agent, context: usage)))

        #expect(store.context(ofAgent: Self.agent) == usage)
        #expect(contextReader.value == 1)
        #expect(otherAgent.value == 0, "another agent's reader stays asleep")
        #expect(sessionReader.value == 0 && sessionsReader.value == 0 && sidebarReader.value == 0, "no session reader wakes")
        await store.stop()
    }

    @Test func anUpsertCarriesTheCurrentContextAndAClearedOneDropsIt() async {
        let (store, link) = await make()
        let usage = ContextUsage(usedTokens: 50, windowTokens: 100)
        await emit(link, store, 2, .agentContext(AgentContext(sessionID: Self.seeded.id, agentID: Self.agent, context: usage)))

        // The daemon's next upsert carries the value it already sent: nothing moves back.
        var renamed = Self.seeded
        renamed.name = "renamed"
        renamed.agents[0].context = usage
        await emit(link, store, 3, .sessionUpserted(renamed))
        #expect(store.context(ofAgent: Self.agent) == usage)

        // `agent.clear` empties it through an upsert.
        var cleared = renamed
        cleared.agents[0].context = nil
        await emit(link, store, 4, .sessionUpserted(cleared))
        #expect(store.context(ofAgent: Self.agent) == nil)
        await store.stop()
    }

    @Test func anEventForAnUnknownSessionOrAgentIsIgnored() async {
        let (store, link) = await make()
        let stranger = AgentID(host: Fixtures.host, local: "nobody")
        await emit(link, store, 2, .agentContext(AgentContext(
            sessionID: SessionID(host: Fixtures.host, local: "gone"), agentID: Self.agent, context: ContextUsage(usedTokens: 1))))
        await emit(link, store, 3, .agentContext(AgentContext(
            sessionID: Self.seeded.id, agentID: stranger, context: ContextUsage(usedTokens: 1))))
        #expect(store.context(ofAgent: Self.agent) == ContextUsage(usedTokens: 10, windowTokens: 100))
        #expect(store.context(ofAgent: stranger) == nil)
        await store.stop()
    }

    @Test func aRemovedSessionsAgentsLoseTheirContext() async {
        let (store, link) = await make()
        await emit(link, store, 2, .sessionRemoved(SessionRemoved(sessionID: Self.seeded.id, projectID: Self.demo.id)))
        #expect(store.context(ofAgent: Self.agent) == nil)
        await store.stop()
    }
}
