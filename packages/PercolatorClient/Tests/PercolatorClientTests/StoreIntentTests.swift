import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct StoreIntentTests {
    @Test(.timeLimit(.minutes(1)))
    func markSeenSendsTheRequestAndReturnsTheDaemonsSession() async throws {
        let project = Fixtures.project()
        var draft = Fixtures.session("main", in: project)
        draft.agents[0].unread = true
        let session = draft
        draft.agents[0].unread = false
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
        #expect(link.intents == [.sessionMarkSeen(SessionSeenParams(sessionID: session.id))])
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
        let error = await #expect(throws: ProtocolError.self) { try await store.markSeen(session.id) }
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

    /// #749: the apps never ask the daemon to remove the worktree; `force` passes through. #1268: their children are kept
    /// (detached) until the apps present `ArchiveFlow`'s questions.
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
        #expect(link.intents == [.sessionArchive(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: true, children: .keep))])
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

    /// #1725
    @Test(.timeLimit(.minutes(1)))
    func browseHostNamesTheSpaceAndCheckDestinationReturnsTheAnswer() async throws {
        let space = SpaceID(host: Fixtures.host, local: "work")
        let directory = HostDirectory(path: "/h/Work", home: "/h", parent: "/h", entries: [], places: ["/h"], projectFolders: [])
        let destination = HostDestination(path: "/h/Work/app", parent: "/h/Work", home: "/h", state: .newFolder)
        let (store, link) = await connectedStore(sessions: []) { request in
            if case .hostBrowse = request { .hostDirectory(directory) } else { .hostDestination(destination) }
        }
        #expect(try await store.browseHost(path: nil, space: space) == directory)
        #expect(try await store.checkDestination(parent: "/h/Work", name: "app", opened: "/h") == destination)
        #expect(link.intents == [
            .hostBrowse(HostBrowseParams(space: space)), .hostCheckDestination(HostDestinationParams(parent: "/h/Work", name: "app", opened: "/h")),
        ])
        await store.stop()
        let (odd, _) = await connectedStore(sessions: []) { _ in .accepted }
        await #expect(throws: ClientError.self) { try await odd.checkDestination(parent: "/", name: nil, opened: nil) }
        await odd.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func browseHostRejectsAnUnexpectedAnswer() async throws {
        let (store, _) = await connectedStore(sessions: []) { _ in .accepted }
        await #expect(throws: ClientError.self) { try await store.browseHost(path: nil) }
        await store.stop()
    }
}
