import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct HomeSessionTests {
    private func liveRoots(_ f: ManagerFixture, _ project: ProjectID) async -> [Session] {
        await f.store.sessions(in: project).filter { $0.status != .archived && $0.workspace == .root }
    }

    /// A project registered straight in the store, as an older daemon left it: no home.
    private func bareProject(_ f: ManagerFixture, path: String? = nil, name: String = "snout") async throws -> Project {
        let path = path ?? f.repo.path
        return try await f.store.addProject(at: path) {
            Project(id: ProjectID(host: ManagerFixture.host), name: name, path: path, isGitRepository: path == f.repo.path)
        }
    }

    private func session(_ f: ManagerFixture, _ project: Project, name: String, at seconds: TimeInterval, workspace: Workspace = .root) async throws -> Session {
        let date = Date(timeIntervalSince1970: seconds)
        let session = Session(
            id: SessionID(host: ManagerFixture.host), projectID: project.id, name: name, workspace: workspace, status: .idle,
            agents: [Agent(id: AgentID(host: ManagerFixture.host), conversationID: nil, previousConversationIDs: [])],
            createdAt: date, lastActivityAt: date
        )
        try await f.store.insert(session)
        return session
    }

    @Test func nameHomeUsesTheProjectsCurrentNameNotAStaleOne() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await bareProject(f, name: "old")
        let staleHome = try await f.manager.ensureHome(project.id)
        #expect(staleHome.name == "old")
        // A rename lands while a resolve that read "old" is suspended.
        _ = try await f.store.updateProject(project.id) { $0.name = "new" }
        let named = try await f.manager.nameHome(staleHome, of: project.id)
        #expect(named.name == "new")
        #expect(await f.store.session(staleHome.id)?.name == "new")
    }

    @Test func addProjectCreatesOneRootHomeNamedAfterTheProject() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let sessions = await f.store.sessions(in: project.id)
        #expect(sessions.count == 1)
        let home = try #require(sessions.first)
        #expect(home.workspace == .root)
        #expect(home.name == "snout")
        #expect(home.accountID == project.defaultAccountID)
        #expect(project.homeSessionID == home.id)
        #expect(await f.store.project(project.id)?.homeSessionID == home.id)
    }

    @Test func theHomeTakesTheProjectDefaultAccount() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let project = try await bareProject(f)
        _ = try await f.manager.setProjectDefaultAccount(SetProjectAccountParams(projectID: project.id, accountID: work.id))
        let home = try await f.manager.ensureHome(project.id)
        #expect(home.accountID == work.id)
    }

    @Test func addingTheSamePathAgainKeepsOneHome() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let first = try await f.manager.addProject(path: f.repo.path)
        let second = try await f.manager.addProject(path: f.repo.path)
        #expect(second == first)
        #expect(await f.store.sessions(in: first.id).count == 1)
    }

    @Test func concurrentAddsOfOnePathMakeOneHome() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        async let a = f.manager.addProject(path: f.repo.path)
        async let b = f.manager.addProject(path: f.repo.path)
        let (first, second) = try await (a, b)
        #expect(first.id == second.id)
        #expect(first.homeSessionID != nil)
        #expect(second.homeSessionID == first.homeSessionID)
        #expect(await f.store.sessions(in: first.id).count == 1)
    }

    @Test func concurrentEnsureHomeCallsShareOneRun() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await bareProject(f)
        async let a = f.manager.ensureHome(project.id)
        async let b = f.manager.ensureHome(project.id)
        let (first, second) = try await (a, b)
        #expect(first.id == second.id)
        #expect(await f.store.sessions(in: project.id).count == 1)
    }

    @Test func aNilHomeAdoptsTheOldestRootSessionAndRenamesIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await bareProject(f)
        let older = try await session(f, project, name: "older", at: 100)
        _ = try await session(f, project, name: "newer", at: 200)
        await f.manager.ensureHomes()
        let stored = try #require(await f.store.project(project.id))
        #expect(stored.homeSessionID == older.id)
        #expect(await f.store.session(older.id)?.name == "snout")
        #expect(await f.store.sessions(in: project.id).count == 2)
    }

    @Test func aNilHomeWithOnlyWorktreeSessionsGetsANewRoot() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await bareProject(f)
        let worktree = try await session(
            f, project, name: "wt", at: 100, workspace: .worktree(path: "/x/wt", branch: "b", baseRef: nil, owned: false)
        )
        await f.manager.ensureHomes()
        let stored = try #require(await f.store.project(project.id))
        let homeID = try #require(stored.homeSessionID)
        #expect(homeID != worktree.id)
        #expect(await f.store.session(homeID)?.workspace == .root)
        #expect(await f.store.sessions(in: project.id).count == 2)
    }

    @Test func anArchivedHomeIsReplaced() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await bareProject(f)
        let old = try await session(f, project, name: "old", at: 100)
        _ = try await f.store.updateSession(old.id) { $0.status = .archived }
        _ = try await f.store.updateProject(project.id) { $0.homeSessionID = old.id }
        await f.manager.ensureHomes()
        let homeID = try #require(await f.store.project(project.id)?.homeSessionID)
        #expect(homeID != old.id)
        #expect(await f.store.session(homeID)?.status != .archived)
        #expect(await f.store.session(homeID)?.name == "snout")
    }

    @Test func anUnknownHomeIDIsReplaced() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await bareProject(f)
        let ghost = SessionID(host: ManagerFixture.host, local: "ghost")
        _ = try await f.store.updateProject(project.id) { $0.homeSessionID = ghost }
        await f.manager.ensureHomes()
        let homeID = try #require(await f.store.project(project.id)?.homeSessionID)
        #expect(homeID != ghost)
        #expect(await f.store.session(homeID) != nil)
    }

    @Test func aHomeNamingAnotherProjectsSessionIsReplaced() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await bareProject(f)
        let otherPath = f.temp.url.appending(path: "other", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: otherPath, withIntermediateDirectories: true)
        let other = try await bareProject(f, path: otherPath.path, name: "other")
        let foreign = try await session(f, other, name: "foreign", at: 100)
        _ = try await f.store.updateProject(project.id) { $0.homeSessionID = foreign.id }
        await f.manager.ensureHomes()
        let homeID = try #require(await f.store.project(project.id)?.homeSessionID)
        #expect(homeID != foreign.id)
        #expect(await f.store.session(homeID)?.projectID == project.id)
    }

    @Test func aMissingHomeIsKept() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await bareProject(f)
        let home = try await session(f, project, name: "snout", at: 100)
        _ = try await f.store.updateSession(home.id) { $0.status = .missing }
        _ = try await f.store.updateProject(project.id) { $0.homeSessionID = home.id }
        await f.manager.ensureHomes()
        #expect(await f.store.project(project.id)?.homeSessionID == home.id)
        #expect(await f.store.sessions(in: project.id).count == 1)
    }

    @Test func ensureHomeIsIdempotent() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let first = try await f.manager.ensureHome(project.id)
        let second = try await f.manager.ensureHome(project.id)
        #expect(first.id == second.id)
        #expect(await f.store.sessions(in: project.id).count == 1)
    }

    @Test func ensureHomeOfAnUnknownProjectIsNotFound() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        await #expect(throws: ProtocolError.self) {
            try await f.manager.ensureHome(ProjectID(host: ManagerFixture.host, local: "nope"))
        }
    }

    @Test func olderStateWithoutHomeSessionIDLoadsAndGetsAHome() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await bareProject(f)
        let file = f.paths.projectDirectory(project.id).appending(path: "project.json")
        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var stored = try #require(object["project"] as? [String: Any])
        stored.removeValue(forKey: "homeSessionID")
        try JSONSerialization.data(withJSONObject: ["version": 1, "project": stored]).write(to: file)

        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        _ = try await reloaded.load()
        #expect(await reloaded.project(project.id)?.homeSessionID == nil)
        let manager = SessionManager(
            store: reloaded, worktrees: WorktreeService(), configLoader: ConfigLoader(paths: f.paths), agents: f.agents,
            terminals: f.terminals, accounts: f.accounts, paths: f.paths, hostID: ManagerFixture.host, now: { ManagerFixture.now }
        )
        await manager.ensureHomes()
        let homeID = try #require(await reloaded.project(project.id)?.homeSessionID)
        #expect(await reloaded.session(homeID)?.workspace == .root)
    }

    @Test func aRestartKeepsTheHome() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        _ = try await reloaded.load()
        let manager = SessionManager(
            store: reloaded, worktrees: WorktreeService(), configLoader: ConfigLoader(paths: f.paths), agents: f.agents,
            terminals: f.terminals, accounts: f.accounts, paths: f.paths, hostID: ManagerFixture.host, now: { ManagerFixture.now }
        )
        await manager.ensureHomes()
        #expect(await reloaded.project(project.id)?.homeSessionID == project.homeSessionID)
        #expect(await reloaded.sessions(in: project.id).count == 1)
    }

    @Test func archivingTheHomeIsRefusedAndItStaysLive() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let homeID = try #require(project.homeSessionID)
        do {
            _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: homeID, removeWorktree: false, force: false))
            Issue.record("expected a refusal")
        } catch let error as ProtocolError {
            #expect(error.code == .invalidRequest)
        }
        #expect(await f.store.session(homeID)?.status != .archived)
    }

    @Test func otherSessionsStillArchive() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let extra = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "extra", workspace: .root)).session
        let archived = try await f.manager.archiveSession(SessionArchiveParams(sessionID: extra.id, removeWorktree: false, force: false))
        #expect(archived.status == .archived)
    }

    @Test func aPlainFolderGetsARootHome() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let folder = f.temp.url.appending(path: "notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let project = try await f.manager.addProject(path: folder.path)
        #expect(project.isGitRepository == false)
        let homeID = try #require(project.homeSessionID)
        let home = try #require(await f.store.session(homeID))
        #expect(home.workspace == .root)
        #expect(home.name == "notes")
    }

    @Test func anUnavailableDefaultAccountFailsEnsureHomeButNotAddProject() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await bareProject(f)
        _ = try await f.store.updateProject(project.id) { $0.defaultAccountID = "ghost" }
        await #expect(throws: ProtocolError.self) { try await f.manager.ensureHome(project.id) }
        await f.manager.ensureHomes()
        #expect(await f.store.project(project.id)?.homeSessionID == nil)
        let readded = try await f.manager.addProject(path: f.repo.path)
        #expect(readded.id == project.id)
        #expect(readded.homeSessionID == nil)
    }

    @Test func ensureHomeRetriesAfterAFailedAttempt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await bareProject(f)
        _ = try await f.store.updateProject(project.id) { $0.defaultAccountID = "ghost" }
        await #expect(throws: ProtocolError.self) { try await f.manager.ensureHome(project.id) }
        _ = try await f.store.updateProject(project.id) { $0.defaultAccountID = nil }
        let home = try await f.manager.ensureHome(project.id)
        #expect(home.workspace == .root)
        #expect(await f.store.session(home.id)?.status != .archived)
        #expect(await f.store.project(project.id)?.homeSessionID == home.id)
    }

    @Test func aUsableDefaultAccountGivesAHomelessProjectItsHome() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await bareProject(f)
        _ = try await f.store.updateProject(project.id) { $0.defaultAccountID = "ghost" }
        await f.manager.ensureHomes()
        #expect(await f.store.project(project.id)?.homeSessionID == nil)
        let updated = try await f.manager.setProjectDefaultAccount(SetProjectAccountParams(projectID: project.id, accountID: nil))
        let homeID = try #require(updated.homeSessionID)
        let home = try #require(await f.store.session(homeID))
        #expect(home.workspace == .root)
        #expect(home.name == "snout")
        #expect(await liveRoots(f, project.id).map(\.id) == [homeID])
    }
}
