import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// #667: `session.removed` drops a session that never finished being created.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreSessionRemovedTests {
    nonisolated static let demo = Fixtures.project("demo")
    nonisolated static let main = Fixtures.session("main", in: demo)
    nonisolated static let creating = Fixtures.session("new", in: demo, status: .creating)

    private func make() async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(
            welcome: Fixtures.welcome(projects: [Self.demo], sessions: [Self.main, Self.creating], seq: 1),
            responder: { request in
                switch request {
                case .deviceList: .devices([])
                case .remoteStatus: .remoteStatus(RemoteStatus(enabled: false, listening: [], connections: 0))
                default: .accepted
                }
            }
        )
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    @Test func theEventDropsOnlyThatSession() async {
        let (store, link) = await make()
        #expect(store.session(Self.creating.id)?.status == .creating)

        link.emit(2, .sessionRemoved(SessionRemoved(sessionID: Self.creating.id, projectID: Self.demo.id)))
        await waitUntil { store.lastSeq == 2 }

        #expect(store.session(Self.creating.id) == nil)
        #expect(store.sessions == [Self.main])
        #expect(store.projects.map(\.id) == [Self.demo.id])
        // An unknown or repeated removal changes nothing.
        link.emit(3, .sessionRemoved(SessionRemoved(sessionID: Self.creating.id, projectID: Self.demo.id)))
        await waitUntil { store.lastSeq == 3 }
        #expect(store.sessions == [Self.main])
        await store.stop()
    }
}
