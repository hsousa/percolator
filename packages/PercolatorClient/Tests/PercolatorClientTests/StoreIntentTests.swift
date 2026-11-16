import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct StoreIntentTests {
    @Test(.timeLimit(.minutes(1)))
    func markSeenSendsTheRequestAndReturnsTheDaemonsSession() async throws {
        let project = Fixtures.project()
        var draft = Fixtures.session("main", in: project)
        draft.unread = true
        let session = draft
        draft.unread = false
        let seen = draft
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project], sessions: [session])) { request in
            if case .sessionMarkSeen(let target) = request, target.sessionID == session.id { return .session(seen) }
            return .failure(ProtocolError(code: .invalidRequest, message: "unexpected"))
        }
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }

        let result = try await store.markSeen(session.id)
        #expect(result.unread == false)
        #expect(link.intents == [.sessionMarkSeen(SessionTarget(sessionID: session.id))])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func openAgentInTerminalAndReturnSendTheRequestsAndReturnTheDaemonsAnswers() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let agent = session.agents[0].id
        let info = TerminalInfo(id: TerminalID(host: Fixtures.host, local: "t"), name: "Claude", command: "exec claude", cwd: "/w", createdAt: Date(timeIntervalSince1970: 0), agentID: agent)
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project], sessions: [session])) { request in
            switch request {
            case .agentOpenInTerminal(let params) where params.agentID == agent && params.interrupt && params.cols == 100: .terminal(info)
            case .agentReturnToRendered(let target) where target.agentID == agent: .session(session)
            default: .failure(ProtocolError(code: .invalidRequest, message: "unexpected"))
            }
        }
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }

        #expect(try await store.openAgentInTerminal(agent, interrupt: true, cols: 100, rows: 30) == info)
        #expect(try await store.returnAgentToRendered(agent) == session)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func updateProjectSettingSendsTheRequestAndUpsertsTheAnswer() async throws {
        let project = Fixtures.project()
        var tinted = project
        tinted.settings = ProjectSettings(entries: [.tint: ProjectSettingEntry(user: .string("#1C7ED6"))])
        let answer = tinted
        let expected = UpdateProjectSettingParams(projectID: project.id, key: .tint, user: .set(.string("#1C7ED6")))
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project], sessions: [])) { request in
            if case .projectUpdateSetting(let params) = request, params == expected { return .project(answer) }
            return .failure(ProtocolError(code: .invalidRequest, message: "unexpected"))
        }
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }

        let result = try await store.updateProjectSetting(project.id, key: .tint, user: .set(.string("#1C7ED6")), shared: nil)
        #expect(result.settings?.effectiveTint == "#1C7ED6")
        #expect(store.projects.first?.settings?.effectiveTint == "#1C7ED6")
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func renameProjectSendsTheRequestAndUpsertsTheAnswer() async throws {
        let project = Fixtures.project()
        var renamed = project
        renamed.name = "Renamed"
        let answer = renamed
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project], sessions: [])) { request in
            if case .projectRename(let params) = request, params.projectID == project.id, params.name == "Renamed" { return .project(answer) }
            return .failure(ProtocolError(code: .invalidRequest, message: "unexpected"))
        }
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }

        let result = try await store.renameProject(project.id, name: "Renamed")
        #expect(result.name == "Renamed")
        #expect(store.projects.first?.name == "Renamed")
        await store.stop()
    }

    @Test func aTurnActiveRefusalComesThroughAsAProtocolError() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project], sessions: [session])) { _ in
            .failure(ProtocolError(code: .turnActive, message: "working"))
        }
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        let error = await #expect(throws: ProtocolError.self) { try await store.openAgentInTerminal(session.agents[0].id, interrupt: false) }
        #expect(error?.code == .turnActive)
        await store.stop()
    }

    // MARK: unarchiveSession

    private func connectedStore(
        sessions: [Session], answer: @escaping @Sendable (Request) -> Response
    ) async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Fixtures.project()], sessions: sessions), responder: answer)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    @Test(.timeLimit(.minutes(1)))
    func unarchiveSessionSendsTheRequestAndReturnsTheDaemonsSession() async throws {
        let archived = Fixtures.session("old", in: Fixtures.project(), status: .archived)
        var draft = archived
        draft.status = .idle
        let restored = draft
        let (store, link) = await connectedStore(sessions: [archived]) { request in
            if case .sessionUnarchive(let target) = request, target.sessionID == archived.id { return .session(restored) }
            return .failure(ProtocolError(code: .invalidRequest, message: "unexpected"))
        }
        let result = try await store.unarchiveSession(archived.id)
        #expect(result == restored)
        #expect(link.intents == [.sessionUnarchive(SessionTarget(sessionID: archived.id))])
        await store.stop()
    }

    /// #749: the apps never ask the daemon to remove the worktree; `force` passes through.
    @Test(.timeLimit(.minutes(1)))
    func archiveSessionNeverAsksForTheWorktreesRemoval() async throws {
        let session = Fixtures.session("live", in: Fixtures.project())
        var draft = session
        draft.status = .archived
        let archived = draft
        let (store, link) = await connectedStore(sessions: [session]) { request in
            if case .sessionArchive = request { return .session(archived) }
            return .failure(ProtocolError(code: .invalidRequest, message: "unexpected"))
        }
        #expect(try await store.archiveSession(session.id, force: true) == archived)
        #expect(link.intents == [.sessionArchive(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: true))])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func unarchiveSessionSurfacesAMissingWorktree() async throws {
        let archived = Fixtures.session("old", in: Fixtures.project(), status: .archived)
        let (store, _) = await connectedStore(sessions: [archived]) { _ in
            .failure(ProtocolError(code: .worktreeMissing, message: "The worktree folder is gone."))
        }
        let error = await #expect(throws: ProtocolError.self) { try await store.unarchiveSession(archived.id) }
        #expect(error?.code == .worktreeMissing)
        #expect(store.session(archived.id)?.status == .archived)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func unarchiveSessionRejectsAnUnexpectedAnswer() async throws {
        let archived = Fixtures.session("old", in: Fixtures.project(), status: .archived)
        let (store, _) = await connectedStore(sessions: [archived]) { _ in .accepted }
        await #expect(throws: ClientError.self) { try await store.unarchiveSession(archived.id) }
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func browseHostSendsThePathAndReturnsTheDirectory() async throws {
        let directory = HostDirectory(path: "/Users/me", home: "/Users/me", parent: "/Users", entries: [HostEntry(name: "Code")], places: ["/Users/me"], projectFolders: [])
        let (store, link) = await connectedStore(sessions: []) { _ in .hostDirectory(directory) }
        #expect(try await store.browseHost(path: "/Users/me") == directory)
        #expect(link.intents == [.hostBrowse(HostBrowseParams(path: "/Users/me"))])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func browseHostRejectsAnUnexpectedAnswer() async throws {
        let (store, _) = await connectedStore(sessions: []) { _ in .accepted }
        await #expect(throws: ClientError.self) { try await store.browseHost(path: nil) }
        await store.stop()
    }
}
