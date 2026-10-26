import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite struct ProjectOrderTests {
    private let grouped = ProjectGrouping(groupByParent: true)

    private func connect(_ link: ScriptedLink) async -> DaemonStore {
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return store
    }

    @Test(.timeLimit(.minutes(1)))
    func aWelcomeKeepsTheDaemonsOrderAndGrouping() async {
        let zed = Fixtures.project("zed")
        let abe = Fixtures.project("abe")
        let store = await connect(ScriptedLink(welcome: Fixtures.welcome(projects: [zed, abe], projectGrouping: grouped)))
        #expect(store.projects.map(\.id) == [zed.id, abe.id])
        #expect(store.projectGrouping == grouped)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aWelcomeWithoutAGroupingGivesTheDefault() async {
        let store = await connect(ScriptedLink(welcome: Fixtures.welcome(projects: [Fixtures.project()])))
        #expect(store.projectGrouping == .default)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anUpsertOfAKnownProjectKeepsItsPosition() async {
        let b = Fixtures.project("b")
        let c = Fixtures.project("c")
        let a = Fixtures.project("a")
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [b, c, a], seq: 1))
        let store = await connect(link)
        var renamed = c
        renamed.name = "renamed"
        link.emit(2, .projectUpserted(renamed))
        await waitUntil { store.lastSeq == 2 }
        #expect(store.projects.map(\.id) == [b.id, c.id, a.id])
        #expect(store.projects[1].name == "renamed")
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aNewProjectIsAppendedAndAFollowingOrderEventPlacesIt() async {
        let b = Fixtures.project("b")
        let c = Fixtures.project("c")
        let a = Fixtures.project("a")
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [b, c], seq: 1))
        let store = await connect(link)
        link.emit(2, .projectUpserted(a))
        await waitUntil { store.lastSeq == 2 }
        #expect(store.projects.map(\.id) == [b.id, c.id, a.id])
        link.emit(3, .projectsOrder(ProjectOrder(grouping: .default, ids: [a.id, b.id, c.id])))
        await waitUntil { store.lastSeq == 3 }
        #expect(store.projects.map(\.id) == [a.id, b.id, c.id])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anOrderEventReordersAndSetsTheGrouping() async {
        let a = Fixtures.project("a")
        let b = Fixtures.project("b")
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [a, b], seq: 1))
        let store = await connect(link)
        link.emit(2, .projectsOrder(ProjectOrder(grouping: grouped, ids: [b.id, a.id])))
        await waitUntil { store.lastSeq == 2 }
        #expect(store.projects.map(\.id) == [b.id, a.id])
        #expect(store.projectGrouping == grouped)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anOrderEventWithTheSameIDsStillSetsTheGrouping() async {
        let a = Fixtures.project("a")
        let b = Fixtures.project("b")
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [a, b], seq: 1))
        let store = await connect(link)
        #expect(store.projectGrouping == .default)
        link.emit(2, .projectsOrder(ProjectOrder(grouping: grouped, ids: [a.id, b.id])))
        await waitUntil { store.lastSeq == 2 }
        #expect(store.projects.map(\.id) == [a.id, b.id])
        #expect(store.projectGrouping == grouped)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anOrderEventSkipsUnknownIDsAndKeepsOmittedProjectsLastInTheirOrder() async {
        let a = Fixtures.project("a")
        let b = Fixtures.project("b")
        let c = Fixtures.project("c")
        let d = Fixtures.project("d")
        let gone = Fixtures.project("gone")
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [a, b, c, d], seq: 1))
        let store = await connect(link)
        link.emit(2, .projectsOrder(ProjectOrder(grouping: grouped, ids: [gone.id, c.id, gone.id, a.id])))
        await waitUntil { store.lastSeq == 2 }
        #expect(store.projects.map(\.id) == [c.id, a.id, b.id, d.id])
        #expect(store.projectGrouping == grouped)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anOrderEventNamingOnlyUnknownProjectsKeepsTheListAndAnEmptyOneToo() async {
        let a = Fixtures.project("a")
        let b = Fixtures.project("b")
        let gone = Fixtures.project("gone")
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [a, b], seq: 1))
        let store = await connect(link)
        link.emit(2, .projectsOrder(ProjectOrder(grouping: grouped, ids: [gone.id])))
        link.emit(3, .projectsOrder(ProjectOrder(grouping: .default, ids: [])))
        await waitUntil { store.lastSeq == 3 }
        #expect(store.projects.map(\.id) == [a.id, b.id])
        #expect(store.projectGrouping == .default)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aReconnectWelcomeReplacesBothOrderAndGrouping() async {
        let a = Fixtures.project("a")
        let b = Fixtures.project("b")
        let first = ScriptedLink(welcome: Fixtures.welcome(projects: [a, b], seq: 1, projectGrouping: grouped))
        let second = ScriptedLink(welcome: Fixtures.welcome(projects: [b, a], seq: 5, projectGrouping: .default))
        let connector = ScriptedConnector()
        connector.enqueue(first)
        connector.enqueue(second)
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        #expect(store.projects.map(\.id) == [a.id, b.id])
        #expect(store.projectGrouping == grouped)
        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") && store.lastSeq == 5 }
        #expect(store.projects.map(\.id) == [b.id, a.id])
        #expect(store.projectGrouping == .default)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func setProjectGroupingSendsTheRequestAndLeavesTheMirrorAlone() async throws {
        let a = Fixtures.project("a")
        let b = Fixtures.project("b")
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [a, b])) { request in
            if case .projectsSetGrouping(let grouping) = request { return .projectGrouping(grouping) }
            return .failure(ProtocolError(code: .invalidRequest, message: "unexpected"))
        }
        let store = await connect(link)
        let answer = try await store.setProjectGrouping(grouped)
        #expect(answer == grouped)
        #expect(link.intents == [.projectsSetGrouping(grouped)])
        #expect(store.projectGrouping == .default)
        #expect(store.projects.map(\.id) == [a.id, b.id])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func setProjectGroupingThrowsOnAnUnexpectedResponse() async {
        let link = ScriptedLink(welcome: Fixtures.welcome()) { _ in .accepted }
        let store = await connect(link)
        await #expect(throws: ClientError.unexpectedResponse) { _ = try await store.setProjectGrouping(.default) }
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func setProjectGroupingSendsCallsInOrderEachAfterTheLastAnswer() async throws {
        let hold = Hold()
        let link = ScriptedLink(welcome: Fixtures.welcome(), responder: { request in
            if case .projectsSetGrouping(let grouping) = request { return .projectGrouping(grouping) }
            return .accepted
        }, beforeAnswering: { request in
            if case .projectsSetGrouping(let grouping) = request, grouping.groupByParent { await hold.arrive() }
        })
        let store = await connect(link)
        let first = Task { try await store.setProjectGrouping(grouped) }
        await hold.arrived()
        let second = Task { try await store.setProjectGrouping(.default) }
        for _ in 0..<20 { await Task.yield() }
        #expect(link.intents == [.projectsSetGrouping(grouped)])
        hold.release()
        #expect(try await first.value == grouped)
        #expect(try await second.value == .default)
        #expect(link.intents == [.projectsSetGrouping(grouped), .projectsSetGrouping(.default)])
        await store.stop()
    }
}
