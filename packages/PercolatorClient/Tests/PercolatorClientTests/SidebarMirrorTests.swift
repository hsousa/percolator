import Foundation
import Observation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct SidebarMirrorTests {
    nonisolated static let group = GroupID(host: Fixtures.host, local: "g")

    private func connect(_ link: ScriptedLink) async -> DaemonStore {
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return store
    }

    nonisolated static func layout(
        _ entries: [SidebarEntry], sessionOrder: [ProjectID: [SessionID]] = [:], projectSpaces: [ProjectID: SpaceID] = [:]
    ) -> SidebarLayout {
        SidebarLayout(entries: entries, sessionOrder: sessionOrder, projectSpaces: projectSpaces)
    }

    @Test(.timeLimit(.minutes(1)))
    func aWelcomeSetsTheLayoutAndKeepsTheDaemonsProjectOrder() async {
        let zed = Fixtures.project("zed")
        let abe = Fixtures.project("abe")
        let layout = Self.layout([.project(zed.id), .group(SidebarGroup(id: Self.group, name: "G", projectIDs: [abe.id]))])
        let store = await connect(ScriptedLink(welcome: Fixtures.welcome(projects: [zed, abe], sidebar: layout)))
        #expect(store.projects.map(\.id) == [zed.id, abe.id])
        #expect(store.sidebar == layout)
        await store.stop()
    }

    /// The Mac reconciles collapsed groups against `sidebar` the moment it sees `.connected`: the Welcome's layout must
    /// already be in place by then (else every collapse key would be dropped as a deleted group's).
    @Test(.timeLimit(.minutes(1)))
    func theWelcomesLayoutIsInPlaceBeforeTheStoreReadsConnected() async {
        let abe = Fixtures.project("abe")
        let layout = Self.layout([.group(SidebarGroup(id: Self.group, name: "G", projectIDs: [abe.id]))])
        let connector = ScriptedConnector()
        connector.enqueue(ScriptedLink(welcome: Fixtures.welcome(projects: [abe], sidebar: layout)))
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        // Each change of `connection` records the layout at that moment (willSet: `connection` still holds the old value,
        // everything set before it holds the new one).
        let seen = LayoutLog()
        Self.recordLayoutOnConnectionChanges(store, into: seen)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        #expect(seen.layouts.withLock { $0.last } == layout)
        await store.stop()
    }

    final class LayoutLog: Sendable {
        let layouts = Mutex<[SidebarLayout]>([])
    }

    private static func recordLayoutOnConnectionChanges(_ store: DaemonStore, into log: LayoutLog) {
        withObservationTracking { _ = store.connection } onChange: {
            MainActor.assumeIsolated {
                log.layouts.withLock { $0.append(store.sidebar) }
                recordLayoutOnConnectionChanges(store, into: log)
            }
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aWelcomeKeepsTheSnapshotsProjectOrderEvenWhenTheLayoutDisagrees() async {
        let zed = Fixtures.project("zed")
        let abe = Fixtures.project("abe")
        let layout = Self.layout([.project(zed.id), .project(abe.id)])
        let store = await connect(ScriptedLink(welcome: Fixtures.welcome(projects: [abe, zed], sidebar: layout)))
        #expect(store.projects.map(\.id) == [abe.id, zed.id])
        #expect(store.sidebar == layout)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aWelcomeWithoutALayoutGivesTheEmptyOne() async {
        let store = await connect(ScriptedLink(welcome: Fixtures.welcome(projects: [Fixtures.project()])))
        #expect(store.sidebar == .empty)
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
    func aNewProjectIsAppendedAndAFollowingSidebarEventPlacesIt() async {
        let b = Fixtures.project("b")
        let c = Fixtures.project("c")
        let a = Fixtures.project("a")
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [b, c], seq: 1))
        let store = await connect(link)
        link.emit(2, .projectUpserted(a))
        await waitUntil { store.lastSeq == 2 }
        #expect(store.projects.map(\.id) == [b.id, c.id, a.id])
        let layout = Self.layout([.project(a.id), .project(b.id), .project(c.id)])
        link.emit(3, .sidebar(layout))
        await waitUntil { store.lastSeq == 3 }
        #expect(store.projects.map(\.id) == [a.id, b.id, c.id])
        #expect(store.sidebar == layout)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aSidebarEventReplacesTheLayoutAndOrdersProjectsIncludingGroupMembers() async {
        let a = Fixtures.project("a")
        let b = Fixtures.project("b")
        let c = Fixtures.project("c")
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [a, b, c], seq: 1, sidebar: Self.layout([.project(a.id), .project(b.id), .project(c.id)])))
        let store = await connect(link)
        let layout = Self.layout([.group(SidebarGroup(id: Self.group, name: "G", projectIDs: [c.id, a.id])), .project(b.id)])
        link.emit(2, .sidebar(layout))
        await waitUntil { store.lastSeq == 2 }
        #expect(store.projects.map(\.id) == [c.id, a.id, b.id])
        #expect(store.sidebar == layout)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aSidebarEventSkipsUnknownIDsAndKeepsOmittedProjectsLastInTheirOrder() async {
        let a = Fixtures.project("a")
        let b = Fixtures.project("b")
        let c = Fixtures.project("c")
        let d = Fixtures.project("d")
        let gone = Fixtures.project("gone")
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [a, b, c, d], seq: 1))
        let store = await connect(link)
        let layout = Self.layout([.project(gone.id), .project(c.id), .group(SidebarGroup(id: Self.group, name: "G", projectIDs: [gone.id, a.id]))])
        link.emit(2, .sidebar(layout))
        await waitUntil { store.lastSeq == 2 }
        #expect(store.projects.map(\.id) == [c.id, a.id, b.id, d.id])
        // The mirror holds the layout as sent; `SidebarModel` drops unknown ids.
        #expect(store.sidebar == layout)
        link.emit(3, .sidebar(.empty))
        await waitUntil { store.lastSeq == 3 }
        #expect(store.projects.map(\.id) == [c.id, a.id, b.id, d.id])
        #expect(store.sidebar == .empty)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aReconnectWelcomeReplacesTheLayout() async {
        let a = Fixtures.project("a")
        let b = Fixtures.project("b")
        let firstLayout = Self.layout([.project(a.id), .project(b.id)])
        let first = ScriptedLink(welcome: Fixtures.welcome(projects: [a, b], seq: 1, sidebar: firstLayout))
        let second = ScriptedLink(welcome: Fixtures.welcome(projects: [b, a], seq: 5))
        let connector = ScriptedConnector()
        connector.enqueue(first)
        connector.enqueue(second)
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        #expect(store.sidebar == firstLayout)
        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") && store.lastSeq == 5 }
        #expect(store.projects.map(\.id) == [b.id, a.id])
        #expect(store.sidebar == .empty)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aProjectRemovalPrunesItFromTheLayout() async {
        let a = Fixtures.project("a")
        let b = Fixtures.project("b")
        let c = Fixtures.project("c")
        let s = Fixtures.session("s", in: a)
        let layout = Self.layout(
            [.project(a.id), .group(SidebarGroup(id: Self.group, name: "G", projectIDs: [b.id, a.id])), .project(c.id)],
            sessionOrder: [a.id: [s.id], b.id: []], projectSpaces: [a.id: SpaceID(host: Fixtures.host, local: "w")]
        )
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [a, b, c], sessions: [s], seq: 1, sidebar: layout))
        let store = await connect(link)
        link.emit(2, .projectRemoved(ProjectRemoved(projectID: a.id)))
        await waitUntil { store.lastSeq == 2 }
        #expect(store.sidebar == Self.layout(
            [.group(SidebarGroup(id: Self.group, name: "G", projectIDs: [b.id])), .project(c.id)], sessionOrder: [b.id: []]
        ))
        // An emptied group stays (an empty named group is valid).
        link.emit(3, .projectRemoved(ProjectRemoved(projectID: b.id)))
        await waitUntil { store.lastSeq == 3 }
        #expect(store.sidebar == Self.layout([.group(SidebarGroup(id: Self.group, name: "G")), .project(c.id)]))
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aLayoutChangeWakesSidebarSessionsReadersAndAnUnchangedOneDoesNot() async {
        let a = Fixtures.project("a")
        let b = Fixtures.project("b")
        let layout = Self.layout([.project(a.id), .project(b.id)])
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [a, b], seq: 1, sidebar: layout))
        let store = await connect(link)
        let woken = Mutex(0)
        withObservationTracking { _ = store.sidebarSessions } onChange: { woken.withLock { $0 += 1 } }
        link.emit(2, .sidebar(layout))
        await waitUntil { store.lastSeq == 2 }
        #expect(woken.withLock { $0 } == 0)
        link.emit(3, .sidebar(Self.layout([.project(b.id), .project(a.id)])))
        await waitUntil { store.lastSeq == 3 }
        #expect(woken.withLock { $0 } == 1)
        await store.stop()
    }

    // MARK: applySidebar

    @Test(.timeLimit(.minutes(1)))
    func applySidebarSendsOneBatchAndLeavesTheMirrorAlone() async throws {
        let a = Fixtures.project("a")
        let b = Fixtures.project("b")
        let answered = Self.layout([.project(b.id), .project(a.id)])
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [a, b])) { request in
            if case .sidebarApply = request { return .sidebarLayout(answered) }
            return .failure(ProtocolError(code: .invalidRequest, message: "unexpected"))
        }
        let store = await connect(link)
        let ops: [SidebarOp] = [.moveProject(b.id, group: nil, index: 0), .setSessionSort(.recentActivity)]
        let answer = try await store.applySidebar(ops)
        #expect(answer == answered)
        #expect(link.intents == [.sidebarApply(SidebarApplyParams(ops: ops))])
        #expect(store.sidebar == .empty)
        #expect(store.projects.map(\.id) == [a.id, b.id])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func applySidebarRethrowsTheDaemonsErrorAndAnUnexpectedResponse() async {
        let refusing = ScriptedLink(welcome: Fixtures.welcome()) { _ in .failure(ProtocolError(code: .notFound, message: "no group")) }
        let store = await connect(refusing)
        await #expect(throws: ProtocolError(code: .notFound, message: "no group")) {
            try await store.applySidebar([.deleteGroup(Self.group)])
        }
        await store.stop()
        let odd = await connect(ScriptedLink(welcome: Fixtures.welcome()) { _ in .accepted })
        await #expect(throws: ClientError.unexpectedResponse) { try await odd.applySidebar([.deleteGroup(Self.group)]) }
        await odd.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func applySidebarSendsCallsInOrderEachAfterTheLastAnswer() async throws {
        let hold = Hold()
        let first: [SidebarOp] = [.setProjectSort(.alphabetical)]
        let second: [SidebarOp] = [.setProjectSort(.manual)]
        let link = ScriptedLink(welcome: Fixtures.welcome(), responder: { _ in .sidebarLayout(.empty) }, beforeAnswering: { request in
            if case .sidebarApply(let params) = request, params.ops == [.setProjectSort(.alphabetical)] { await hold.arrive() }
        })
        let store = await connect(link)
        let one = Task { try await store.applySidebar(first) }
        await hold.arrived()
        let two = Task { try await store.applySidebar(second) }
        for _ in 0..<20 { await Task.yield() }
        #expect(link.intents == [.sidebarApply(SidebarApplyParams(ops: first))])
        hold.release()
        _ = try await one.value
        _ = try await two.value
        #expect(link.intents == [.sidebarApply(SidebarApplyParams(ops: first)), .sidebarApply(SidebarApplyParams(ops: second))])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anEarlierFailureDoesNotBlockTheNextCall() async throws {
        let link = ScriptedLink(welcome: Fixtures.welcome()) { request in
            if case .sidebarApply(let params) = request, params.ops == [.deleteGroup(Self.group)] {
                return .failure(ProtocolError(code: .notFound, message: "no group"))
            }
            return .sidebarLayout(.empty)
        }
        let store = await connect(link)
        await #expect(throws: ProtocolError.self) { try await store.applySidebar([.deleteGroup(Self.group)]) }
        #expect(try await store.applySidebar([.setSessionSort(.manual)]) == .empty)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func createGroupGeneratesAnIDOnTheStoresHostAndSendsIt() async throws {
        let a = Fixtures.project("a")
        let b = Fixtures.project("b")
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [a, b], sidebar: Self.layout([.project(a.id), .project(b.id)]))) { _ in .sidebarLayout(.empty) }
        let store = await connect(link)
        let id = try await store.createGroup(name: "Work", containing: [b.id])
        #expect(id.host == Fixtures.host)
        #expect(link.intents == [.sidebarApply(SidebarApplyParams(ops: [.createGroup(id, name: "Work", index: 2, projectIDs: [b.id])]))])
        let other = try await store.createGroup(name: "Play", at: 0)
        #expect(other != id)
        #expect(link.intents.last == .sidebarApply(SidebarApplyParams(ops: [.createGroup(other, name: "Play", index: 0, projectIDs: [])])))
        #expect(store.sidebar == Self.layout([.project(a.id), .project(b.id)]))
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func createGroupBeforeAnyWelcomeThrowsAndSendsNothing() async {
        let store = DaemonStore(connector: ScriptedConnector(), sleep: SleepGate().sleeper)
        await #expect(throws: ClientError.connectionClosed) { try await store.createGroup(name: "x") }
    }
}
