import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreNotificationsTests {
    static let project = Fixtures.project()
    static let main = Fixtures.session("main", in: project)
    static let other = Fixtures.session("other", in: project, created: 1)
    static let all = Set(NotificationKind.allCases)

    static func welcome() -> Welcome { Fixtures.welcome(projects: [project], sessions: [main, other]) }

    static func note(_ id: String, _ session: Session = main, _ kind: NotificationKind = .finished) -> HostNotification {
        HostNotification(id: id, sessionID: session.id, kind: kind)
    }

    private func connected(_ link: ScriptedLink, connector: ScriptedConnector = ScriptedConnector(), gate: SleepGate = SleepGate(),
                           kinds: Set<NotificationKind> = all, viewing: ViewedAgents = []) async -> DaemonStore {
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.setNotificationFilter(kinds: kinds, viewing: viewing)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        await store.notificationsSettled()
        return store
    }

    /// Returns once the pump took `count` pushes in all (delivered or dropped).
    private func pumped(_ store: DaemonStore, _ count: Int) async {
        while store.notifications.received < count, !Task.isCancelled { await Task.yield() }
    }

    /// Returns once the pump waits for the mirror (its timeout asked of the gate; not observable: polled).
    private func waitingForMirror(_ gate: SleepGate) async {
        while !gate.durations.contains(DaemonStore.mirrorWait), !Task.isCancelled { await Task.yield() }
    }

    /// The next `count` notifications the store delivers.
    private func next(_ store: DaemonStore, _ count: Int = 1) async -> [SessionNotification] {
        var result: [SessionNotification] = []
        for await note in store.notificationEvents {
            result.append(note)
            if result.count == count { break }
        }
        return result
    }

    @Test func subscribesAfterWelcomeWithTheStoredFilter() async {
        let link = ScriptedLink(welcome: Self.welcome())
        let store = await connected(link, kinds: [.waiting, .finished], viewing: [Self.other.id])
        #expect(link.subscribes.count == 1)
        let sent = link.subscribes.first
        #expect(Set(sent?.kinds ?? []) == [.waiting, .finished])
        #expect(sent?.viewing == [Self.other.id])
        link.notify(Self.note("n1"))
        #expect(await next(store).map(\.sessionID) == [Self.main.id])
        await store.stop()
    }

    @Test func theDefaultFilterIncludesTerminalAndItsPushIsDelivered() async {
        #expect(Self.all.contains(.terminal))
        let link = ScriptedLink(welcome: Self.welcome())
        let store = await connected(link)
        #expect(link.subscribes.first?.kinds.contains(.terminal) == true)
        let terminal = TerminalID(host: Self.main.id.host, local: "t1")
        link.notify(HostNotification(
            id: "t", sessionID: Self.main.id, kind: .terminal, terminalID: terminal, title: "Build", body: nil))
        let got = await next(store)
        #expect(got.map(\.kind) == [.terminal])
        #expect(got.first?.terminalID == terminal)
        #expect(got.first?.title == "Build")
        #expect(got.first?.body == nil)
        await store.stop()
    }

    @Test func aFilterSetBetweenLinksIsSentOnlyToTheNext() async {
        let first = ScriptedLink(welcome: Self.welcome())
        let second = ScriptedLink(welcome: Self.welcome())
        let connector = ScriptedConnector()
        let gate = SleepGate()
        let store = await connected(first, connector: connector, gate: gate, kinds: [.finished])
        first.drop()
        await waitUntil { store.connection != .connected(daemonVersion: "test") }
        store.setNotificationFilter(kinds: [.stopped], viewing: [])
        await store.notificationsSettled()
        // Nothing went to the dead link.
        #expect(first.subscribes == [NotificationsSubscribeParams(kinds: [.finished], viewing: [])])
        connector.enqueue(second)
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") && store.link as? ScriptedLink === second }
        await store.notificationsSettled()
        #expect(second.subscribes == [NotificationsSubscribeParams(kinds: [.stopped], viewing: [])])
        await store.stop()
    }

    @Test func emptyKindsSendNoSubscribeAtConnect() async {
        let link = ScriptedLink(welcome: Self.welcome())
        let store = await connected(link, kinds: [])
        #expect(link.subscribes.isEmpty)
        await store.stop()
    }

    @Test func resubscribesAfterAReconnect() async {
        let first = ScriptedLink(welcome: Self.welcome())
        let second = ScriptedLink(welcome: Self.welcome())
        let connector = ScriptedConnector()
        let gate = SleepGate()
        let store = await connected(first, connector: connector, gate: gate, kinds: [.finished], viewing: [Self.other.id])
        store.setNotificationFilter(kinds: [.stopped], viewing: [])
        await store.notificationsSettled()
        connector.enqueue(second)
        first.drop()
        await waitUntil { store.connection != .connected(daemonVersion: "test") }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") && store.link as? ScriptedLink === second }
        await store.notificationsSettled()
        // The latest filter, on the new connection's stream.
        #expect(second.subscribes == [NotificationsSubscribeParams(kinds: [.stopped], viewing: [])])
        second.notify(Self.note("n2", Self.main, .stopped))
        #expect(await next(store).map(\.kind) == [.stopped])
        await store.stop()
    }

    @Test func aFilterChangeWhileConnectedSendsAnUpdate() async {
        let link = ScriptedLink(welcome: Self.welcome())
        let store = await connected(link, kinds: [.finished])
        store.setNotificationFilter(kinds: [.finished, .waiting], viewing: [Self.main.id])
        await store.notificationsSettled()
        #expect(link.subscribes.count == 2)
        #expect(Set(link.subscribes.last?.kinds ?? []) == [.finished, .waiting])
        #expect(link.subscribes.last?.viewing == [Self.main.id])
        // The same filter again sends nothing.
        store.setNotificationFilter(kinds: [.waiting, .finished], viewing: [Self.main.id])
        await store.notificationsSettled()
        #expect(link.subscribes.count == 2)
        await store.stop()
    }

    @Test func emptyKindsDeliverNothing() async {
        let link = ScriptedLink(welcome: Self.welcome())
        let store = await connected(link, kinds: [.finished])
        store.setNotificationFilter(kinds: [], viewing: [])
        await store.notificationsSettled()
        #expect(link.subscribes.last == NotificationsSubscribeParams(kinds: [], viewing: []))
        // A push the previous filter wanted, still in flight when it emptied, is dropped by the store.
        link.notify(Self.note("late", Self.main, .finished))
        await pumped(store, 1)
        store.setNotificationFilter(kinds: [.finished], viewing: [])
        await store.notificationsSettled()
        link.notify(Self.note("n3", Self.other, .finished))
        #expect(await next(store).map(\.sessionID) == [Self.other.id])
        await store.stop()
    }

    @Test func kindsAndViewingAreFilteredOnArrivalToo() async {
        let link = ScriptedLink(welcome: Self.welcome())
        let store = await connected(link, kinds: [.finished], viewing: [Self.other.id])
        link.notify(Self.note("wrong-kind", Self.main, .stopped))
        link.notify(Self.note("viewed", Self.other))
        link.notify(Self.note("ok", Self.main))
        let delivered = await next(store)
        #expect(delivered.map(\.sessionID) == [Self.main.id])
        #expect(delivered.map(\.kind) == [.finished])
        await store.stop()
    }

    @Test func anUnknownSessionIsIgnored() async {
        let link = ScriptedLink(welcome: Self.welcome())
        let store = await connected(link)
        let ghost = Fixtures.session("ghost", in: Self.project)
        link.notify(Self.note("ghost", ghost))
        link.notify(Self.note("known", Self.other))
        #expect(await next(store).map(\.sessionID) == [Self.other.id])
        await store.stop()
    }

    @Test func mapsFromTheMirror() async {
        var waiting = Self.main
        waiting.agents[0].pendingRequest = PendingRequestSummary(requestID: "r1", kind: .approval, tool: "Bash", detail: "ls")
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [waiting]))
        let store = await connected(link)
        let agent = waiting.agents[0].id
        link.notify(HostNotification(
            id: "w", sessionID: waiting.id, kind: .waiting, approval: HostNotificationApproval(agent: agent, request: "r1")))
        #expect(await next(store) == [SessionNotification(
            sessionID: waiting.id, kind: .waiting, sessionName: "main", projectName: "demo", detail: "ls",
            approval: ApprovalRef(agent: agent, request: "r1"), tool: "Bash")])
        await store.stop()
    }

    @Test func aRefusedSubscribeNeitherCrashesNorRetries() async {
        let link = ScriptedLink(welcome: Self.welcome()) { request in
            if case .notificationsSubscribe = request { return .failure(ProtocolError(code: .invalidRequest, message: "no service")) }
            return .accepted
        }
        let store = await connected(link)
        #expect(link.subscribes.count == 1)
        #expect(store.connection == .connected(daemonVersion: "test"))
        // Nothing is retried on its own; a filter change tries again (a follow, the first having failed).
        await store.notificationsSettled()
        #expect(link.subscribes.count == 1)
        store.setNotificationFilter(kinds: [.finished], viewing: [])
        await store.notificationsSettled()
        #expect(link.subscribes.count == 2)
        await store.stop()
    }

    @Test func filterUpdatesLandInOrder() async {
        let hold = Hold()
        let held = Mutex(false)
        let link = ScriptedLink(welcome: Self.welcome(), beforeAnswering: { request in
            guard case .notificationsSubscribe = request, held.withLock({ first in defer { first = true }; return !first }) else { return }
            await hold.arrive()
        })
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.setNotificationFilter(kinds: [.finished], viewing: [])
        store.start()
        await withDeadline("the held subscribe") { await hold.arrived() } unpark: { hold.unpark() }
        // While the connect-time subscribe is unanswered, three changes come in: only the newest is sent, after it.
        store.setNotificationFilter(kinds: [.waiting], viewing: [])
        store.setNotificationFilter(kinds: [.stopped], viewing: [])
        store.setNotificationFilter(kinds: [.limitReached], viewing: [Self.main.id])
        hold.release()
        await store.notificationsSettled()
        #expect(link.subscribes == [
            NotificationsSubscribeParams(kinds: [.finished], viewing: []),
            NotificationsSubscribeParams(kinds: [.limitReached], viewing: [Self.main.id]),
        ])
        await store.stop()
    }

    @Test func theEventStreamOutlivesReconnects() async {
        let first = ScriptedLink(welcome: Self.welcome())
        let second = ScriptedLink(welcome: Self.welcome())
        let connector = ScriptedConnector()
        let gate = SleepGate()
        let store = await connected(first, connector: connector, gate: gate)
        first.notify(Self.note("a"))
        #expect(await next(store).count == 1)
        connector.enqueue(second)
        first.drop()
        await waitUntil { store.connection != .connected(daemonVersion: "test") }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") && store.link as? ScriptedLink === second }
        await store.notificationsSettled()
        second.notify(Self.note("b", Self.other))
        #expect(await next(store).map(\.sessionID) == [Self.other.id])
        await store.stop()
    }
    @Test func aWaitingPushAheadOfItsSessionUpdateWaitsOneTurnForTheMirror() async {
        let link = ScriptedLink(welcome: Self.welcome())
        let store = await connected(link)
        var waiting = Self.main
        waiting.agents[0].pendingRequest = PendingRequestSummary(requestID: "r1", kind: .approval, tool: "Bash", detail: "ls")
        let agent = waiting.agents[0].id
        // The push overtakes the upsert that gives the agent its request.
        link.notify(HostNotification(
            id: "w", sessionID: waiting.id, kind: .waiting, approval: HostNotificationApproval(agent: agent, request: "r1")))
        link.emit(1, .sessionUpserted(waiting))
        #expect(await next(store) == [SessionNotification(
            sessionID: waiting.id, kind: .waiting, sessionName: "main", projectName: "demo", detail: "ls",
            approval: ApprovalRef(agent: agent, request: "r1"), tool: "Bash")])
        await store.stop()
    }

    /// #438: over a remote link the upsert can land well after the push: the push waits for it (up to
    /// `DaemonStore.mirrorWait`), so the notification names the tool instead of "a tool".
    @Test func aWaitingPushWaitsForALateSessionUpdate() async {
        let link = ScriptedLink(welcome: Self.welcome())
        let gate = SleepGate()
        let store = await connected(link, gate: gate)
        var waiting = Self.main
        waiting.agents[0].pendingRequest = PendingRequestSummary(requestID: "r1", kind: .approval, tool: "Bash", detail: "ls")
        let agent = waiting.agents[0].id
        link.notify(HostNotification(
            id: "w", sessionID: waiting.id, kind: .waiting, approval: HostNotificationApproval(agent: agent, request: "r1")))
        // The pump is waiting (its timeout asked for), and nothing was delivered yet.
        await waitingForMirror(gate)
        #expect(store.notifications.received == 0)
        link.emit(1, .sessionUpserted(waiting))
        #expect(await next(store).first?.tool == "Bash")
        await store.stop()
    }

    /// ADR 0056: only the shown agent's push is dropped, also when it was in flight as its tab was selected.
    @Test func onlyTheShownAgentsPushIsDropped() async {
        let link = ScriptedLink(welcome: Self.welcome())
        let shown = Self.main.agents[0].id
        let hidden = AgentID(host: Fixtures.host, local: "hidden")
        let store = await connected(link, viewing: ViewedAgents(sessions: [Self.main.id], agents: [shown]))
        #expect(link.subscribes.first?.viewingAgents == [shown])
        for (id, agent) in [("a", shown), ("b", hidden)] {
            link.notify(HostNotification(id: id, sessionID: Self.main.id, kind: .finished, agentID: agent))
        }
        #expect(await next(store).map(\.agentID) == [hidden])
        await store.stop()
    }

    /// A question's push waits too: without the upsert it would lose its wording and Reply.
    @Test func aQuestionPushWaitsForALateSessionUpdate() async {
        let link = ScriptedLink(welcome: Self.welcome())
        let gate = SleepGate()
        let store = await connected(link, gate: gate)
        var waiting = Self.main
        waiting.agents[0].pendingRequest = PendingRequestSummary(requestID: "q1", kind: .question, tool: "AskUserQuestion", detail: "Which?")
        link.notify(HostNotification(id: "w", sessionID: waiting.id, kind: .waiting))
        await waitingForMirror(gate)
        link.emit(1, .sessionUpserted(waiting))
        let delivered = await next(store)
        #expect(delivered.first?.question == ApprovalRef(agent: waiting.agents[0].id, request: "q1"))
        #expect(delivered.first?.detail == "Which?")
        await store.stop()
    }

    @Test func aWaitingPushWhoseUpdateNeverComesIsDeliveredAfterTheWait() async {
        let link = ScriptedLink(welcome: Self.welcome())
        let gate = SleepGate()
        let store = await connected(link, gate: gate)
        let agent = Self.main.agents[0].id
        link.notify(HostNotification(
            id: "w", sessionID: Self.main.id, kind: .waiting, approval: HostNotificationApproval(agent: agent, request: "r1")))
        await waitingForMirror(gate)
        gate.release()
        let delivered = await next(store)
        #expect(delivered.first?.approval == ApprovalRef(agent: agent, request: "r1"))
        #expect(delivered.first?.tool == nil)
        await store.stop()
    }

    @Test func aLinkLostMidUpdateRefollowsOnTheNextWithTheLatestFilter() async {
        let hold = Hold()
        let first = ScriptedLink(welcome: Self.welcome(), beforeAnswering: { request in
            guard case .notificationsSubscribe(let params) = request, params.kinds == [.waiting] else { return }
            await hold.arrive()
        }, throwsAfterDrop: true)
        let second = ScriptedLink(welcome: Self.welcome())
        let connector = ScriptedConnector()
        let gate = SleepGate()
        let store = await connected(first, connector: connector, gate: gate, kinds: [.finished])
        store.setNotificationFilter(kinds: [.waiting], viewing: [])
        await withDeadline("the held update") { await hold.arrived() } unpark: { hold.unpark() }
        connector.enqueue(second)
        first.drop()
        await waitUntil { store.connection != .connected(daemonVersion: "test") }
        // Queued behind the update in flight, which then throws (the link is gone).
        store.setNotificationFilter(kinds: [.stopped], viewing: [])
        hold.release()
        await store.notificationsSettled()
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") && store.link as? ScriptedLink === second }
        await store.notificationsSettled()
        #expect(first.subscribes.map(\.kinds) == [[.finished], [.waiting]])
        #expect(second.subscribes == [NotificationsSubscribeParams(kinds: [.stopped], viewing: [])])
        second.notify(Self.note("s", Self.main, .stopped))
        #expect(await next(store).map(\.kind) == [.stopped])
        await store.stop()
    }

    @Test func theEventStreamOutlivesStopAndStart() async {
        let first = ScriptedLink(welcome: Self.welcome())
        let second = ScriptedLink(welcome: Self.welcome())
        let connector = ScriptedConnector()
        let store = await connected(first, connector: connector)
        first.notify(Self.note("a"))
        #expect(await next(store).count == 1)
        await store.stop()
        connector.enqueue(second)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") && store.link as? ScriptedLink === second }
        await store.notificationsSettled()
        second.notify(Self.note("b", Self.other))
        #expect(await next(store).map(\.sessionID) == [Self.other.id])
        await store.stop()
    }

    @Test func closingTheStoreEndsTheEventStream() async {
        let link = ScriptedLink(welcome: Self.welcome())
        let store = await connected(link)
        let events = store.notificationEvents
        await store.close()
        #expect(link.closed)
        #expect(!store.isRunning)
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == nil)
    }

    @Test func aDiscardedStoreEndsTheEventStream() async {
        let link = ScriptedLink(welcome: Self.welcome())
        var store: DaemonStore? = await connected(link)
        let events = store!.notificationEvents
        await store?.stop()
        store = nil
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == nil)
    }
}
