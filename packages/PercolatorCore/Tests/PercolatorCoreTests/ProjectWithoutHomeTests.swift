import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore
@_spi(Testing) import PercolatorStore

/// ADR 0020 (#893): a project has no home session. `project.add` makes none but its workspace (ADR 0067), nothing recreates
/// one, every other session is ordinary; an older `homeSessionID` is ignored and a stored `.home` tab is dropped on load.
@Suite(.timeLimit(.minutes(1))) struct ProjectWithoutHomeTests {
    /// The project's oldest live root session (what an older daemon made its home), else a new root session.
    static func formerHome(_ f: ManagerFixture, _ projectID: ProjectID) async throws -> Session {
        let roots = await f.store.listedSessions(in: projectID).filter { $0.status != .archived && $0.workspace == .root }
        if let oldest = roots.min(by: { $0.createdAt < $1.createdAt }) { return oldest }
        return try await f.manager.createSession(SessionCreateParams(projectID: projectID, name: "former", workspace: .root)).session
    }

    private func reloaded(_ f: ManagerFixture) async throws -> StateStore {
        await f.store.flush()
        let store = StateStore(paths: f.paths, hub: EventHub())
        _ = try await store.load()
        return store
    }

    /// Writes `homeSessionID` into the project's stored payload, as a daemon before #893 left it.
    static func writeStoredHome(_ id: SessionID, of projectID: ProjectID, paths: PercolatorPaths) throws {
        let encoder = PercolatorJSON.encoder()
        encoder.userInfo[.persistsLegacyProjectSettings] = true
        let stored = try #require(try StateRows.projects(paths).first { $0.id == projectID })
        var object = try #require(try JSONSerialization.jsonObject(with: encoder.encode(stored)) as? [String: Any])
        object["homeSessionID"] = id.description
        let json = try #require(String(data: try JSONSerialization.data(withJSONObject: object), encoding: .utf8))
        try StateRows.seedRaw(paths, project: (id: projectID.description, json: json))
    }

    /// The project's stored payload text.
    private static func storedProjectJSON(_ projectID: ProjectID, paths: PercolatorPaths) throws -> String {
        let database = try DaemonDatabase.open(at: paths.databaseFile)
        defer { try? database.close() }
        let row = try #require(try database.read { try $0.projects() }.first { $0.id == projectID.description })
        return String(decoding: row.json, as: UTF8.self)
    }

    /// A root session as an older daemon stored its home: named `name`, its layout leading with a Home tab.
    static func storedHome(projectID: ProjectID, name: String, host: HostID, at date: Date) -> Session {
        let agent = Agent(id: AgentID(host: host), conversationID: nil, previousConversationIDs: [])
        let homeTab = Surface.unknown(kind: "home", id: nil)
        return Session(
            id: SessionID(host: host), projectID: projectID, name: name, workspace: .root, status: .idle, agents: [agent],
            createdAt: date, lastActivityAt: date, layout: SessionLayout(main: [homeTab, .agent(agent.id)], side: [homeTab])
        )
    }

    @Test func addProjectCreatesNoSession() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        #expect(await f.store.listedSessions(in: project.id).isEmpty)
        let again = try await f.manager.addProject(path: f.repo.path)
        #expect(again.id == project.id)
        #expect(await f.store.listedSessions(in: project.id).isEmpty)
    }

    @Test func aPlainFolderProjectCreatesNoSession() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let folder = f.temp.url.appending(path: "notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let project = try await f.manager.addProject(path: folder.path)
        #expect(project.isGitRepository == false)
        #expect(await f.store.listedSessions(in: project.id).isEmpty)
    }

    @Test func settingTheDefaultAccountCreatesNoSession() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.manager.setProjectDefaultAccount(SetProjectAccountParams(projectID: project.id, accountID: work.id))
        #expect(await f.store.listedSessions(in: project.id).isEmpty)
    }

    @Test func archivingTheLastSessionLeavesAnEmptyProjectAlsoAfterARestart() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let root = try await Self.formerHome(f, project.id)
        let archived = try await f.manager.archiveSession(SessionArchiveParams(sessionID: root.id, removeWorktree: false, force: false))
        #expect(archived.status == .archived)
        #expect(await f.store.listedSessions(in: project.id).allSatisfy { $0.status == .archived })
        let store = try await reloaded(f)
        #expect(await store.project(project.id) != nil)
        #expect(await store.listedSessions(in: project.id).allSatisfy { $0.status == .archived })
    }

    @Test func aFormerHomeRenamesAndAProjectRenameLeavesItsName() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let root = try await Self.formerHome(f, project.id)
        let renamed = try await f.manager.renameSession(SessionRenameParams(sessionID: root.id, name: "Custom"))
        #expect(renamed.name == "Custom")
        _ = try await f.manager.renameProject(ProjectRenameParams(projectID: project.id, name: "Snout Two"))
        #expect(await f.store.session(root.id)?.name == "Custom")
    }

    @Test func aStoredHomeLoadsAsAnOrdinarySessionWithoutItsHomeTabs() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.store.addProject(at: f.repo.path) {
            Project(id: ProjectID(host: ManagerFixture.host), name: "snout", path: f.repo.path, isGitRepository: true)
        }
        let home = Self.storedHome(projectID: project.id, name: "former", host: ManagerFixture.host, at: ManagerFixture.now)
        try await f.store.insert(home)
        await f.store.flush()
        try Self.writeStoredHome(home.id, of: project.id, paths: f.paths)

        let store = try await reloaded(f)
        let loaded = try #require(await store.session(home.id))
        #expect(loaded.name == "former")
        #expect(loaded.layout?.main == [.agent(home.agents[0].id)])
        #expect(loaded.layout?.side == [])
        #expect(await store.sessions(in: project.id).map(\.id) == [home.id])
        // Written back without the key once the project is saved again.
        _ = try await store.updateProject(project.id) { $0.name = "snout two" }
        await store.flush()
        #expect(try !Self.storedProjectJSON(project.id, paths: f.paths).contains("homeSessionID"))
    }

    @Test func otherUnknownTabsSurviveTheLoad() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.store.addProject(at: f.repo.path) {
            Project(id: ProjectID(host: ManagerFixture.host), name: "snout", path: f.repo.path, isGitRepository: true)
        }
        var session = Self.storedHome(projectID: project.id, name: "s", host: ManagerFixture.host, at: ManagerFixture.now)
        let future = Surface.unknown(kind: "hologram", id: "h1")
        session.layout = SessionLayout(main: [.agent(session.agents[0].id), future])
        try await f.store.insert(session)
        let store = try await reloaded(f)
        #expect(await store.session(session.id)?.layout?.main == [.agent(session.agents[0].id), future])
    }
}
