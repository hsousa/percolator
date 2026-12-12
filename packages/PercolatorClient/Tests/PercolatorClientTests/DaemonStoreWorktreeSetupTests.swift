import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// Run Setup Again (#1374): when it applies, and the request it sends.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreWorktreeSetupTests {
    private static let worktree = Workspace.worktree(path: "/w/feature", branch: "feature", baseRef: "main", owned: true)

    private static func session(_ name: String, status: SessionStatus = .idle, workspace: Workspace = worktree) -> Session {
        var session = Fixtures.session(name, in: Fixtures.project(), status: status)
        session.workspace = workspace
        return session
    }

    private func connected(_ sessions: [Session], protocolVersion: Int = ProtocolVersion.current) async -> (DaemonStore, ScriptedLink) {
        var welcome = Fixtures.welcome(projects: [Fixtures.project()], sessions: sessions)
        welcome.protocolVersion = protocolVersion
        let link = ScriptedLink(welcome: welcome) { request in
            if case .sessionRunSetup(let target) = request, let session = sessions.first(where: { $0.id == target.sessionID }) {
                return .session(session)
            }
            return .failure(ProtocolError(code: .invalidRequest, message: "no setup"))
        }
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    @Test func appliesToALiveWorktreeSessionOnly() async {
        let live = Self.session("live")
        let root = Self.session("root", workspace: .root)
        let archived = Self.session("old", status: .archived)
        let creating = Self.session("new", status: .creating)
        let (store, _) = await connected([live, root, archived, creating])
        #expect(store.canRunSetup(live))
        #expect(!store.canRunSetup(root))
        #expect(!store.canRunSetup(archived))
        #expect(!store.canRunSetup(creating))
        await store.stop()
    }

    @Test func anOlderDaemonHidesIt() async {
        let live = Self.session("live")
        let (store, _) = await connected([live], protocolVersion: 190)
        #expect(!store.canRunSetup(live))
        await store.stop()
    }

    @Test func runSetupSendsTheRequestAndSurfacesARefusal() async throws {
        let live = Self.session("live")
        let (store, link) = await connected([live])
        try await store.runSetup(live.id)
        #expect(link.intents == [.sessionRunSetup(SessionTarget(sessionID: live.id))])
        let error = await #expect(throws: ProtocolError.self) { try await store.runSetup(SessionID(host: Fixtures.host, local: "gone")) }
        #expect(error?.code == .invalidRequest)
        await store.stop()
    }
}
