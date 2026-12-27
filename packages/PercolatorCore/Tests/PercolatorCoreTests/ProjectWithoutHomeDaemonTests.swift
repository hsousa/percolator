import Foundation
import Testing
import PercolatorProtocol
import PercolatorClient
@testable import PercolatorCore

/// ADR 0020 (#893) through a daemon start: state an older daemon left (a stored home with Home tabs, a project whose
/// only session is archived) loads as it is; startup adopts and renames nothing, and makes only each project's workspace.
@Suite(.serialized, .timeLimit(.minutes(1))) struct ProjectWithoutHomeDaemonTests {
    @Test func startupKeepsAFormerHomeAsItIsAndRecreatesNothing() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url, name: "snout")
        let emptyRepo = try await GitFixture.makeRepository(in: temp.url, name: "empty")
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createDirectories()
        let host = try HostIdentity.loadOrCreate(paths: paths)
        let date = Date(timeIntervalSince1970: 1_792_000_000)

        let store = StateStore(paths: paths, hub: EventHub())
        _ = try await store.load()
        let project = try await store.addProject(at: repo.path) {
            Project(id: ProjectID(host: host), name: "snout", path: repo.path, isGitRepository: true)
        }
        let home = ProjectWithoutHomeTests.storedHome(projectID: project.id, name: "former", host: host, at: date)
        try await store.insert(home)
        let empty = try await store.addProject(at: emptyRepo.path) {
            Project(id: ProjectID(host: host), name: "empty", path: emptyRepo.path, isGitRepository: true)
        }
        var archived = ProjectWithoutHomeTests.storedHome(projectID: empty.id, name: "gone", host: host, at: date)
        archived.status = .archived
        try await store.insert(archived)
        await store.flush()
        try ProjectWithoutHomeTests.writeStoredHome(home.id, of: project.id, paths: paths)
        try ProjectWithoutHomeTests.writeStoredHome(archived.id, of: empty.id, paths: paths)

        let daemon = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        try await daemon.start()
        defer { await daemon.stop() }
        let (client, welcome) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await client.close() } }

        let sessions = welcome.snapshot.sessions
        let workspaces = Set(welcome.snapshot.projects.compactMap(\.workspaceSessionID))
        #expect(workspaces.count == 2)
        let ids: Set<SessionID> = Set(sessions.map(\.id)).subtracting(workspaces)
        #expect(ids == [home.id, archived.id])
        let former = try #require(sessions.first { $0.id == home.id })
        #expect(former.name == "former")
        #expect(former.status == .idle)
        #expect(former.layout?.main == [.agent(home.agents[0].id)])
        #expect(former.layout?.side == [])
        #expect(sessions.first { $0.id == archived.id }?.status == .archived)
    }
}
