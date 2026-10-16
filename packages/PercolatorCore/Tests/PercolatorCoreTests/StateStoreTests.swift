import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite struct StateStoreTests {
    static let host = HostID(rawValue: "test")

    func makeSession(_ local: String, project: ProjectID, at seconds: TimeInterval) -> Session {
        let date = Date(timeIntervalSince1970: seconds)
        return Session(
            id: SessionID(host: Self.host, local: local), projectID: project, name: local, workspace: .root,
            status: .idle, agents: [], createdAt: date, lastActivityAt: date
        )
    }

    @Test func persistsAndReloadsProjectsAndSessions() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url)
        try paths.createDirectories()

        let project = Project(id: ProjectID(host: Self.host, local: "p1"), name: "snout", path: "/x/snout", isGitRepository: true)
        let store = StateStore(paths: paths)
        try await store.save(project)
        try await store.save(makeSession("b", project: project.id, at: 2))
        try await store.save(makeSession("a", project: project.id, at: 1))

        let reloaded = StateStore(paths: paths)
        try await reloaded.load()
        #expect(await reloaded.projects == [project])
        #expect(await reloaded.sessions(in: project.id).map(\.name) == ["a", "b"])
        #expect(await reloaded.snapshot.sessions.count == 2)
        #expect(FileManager.default.fileExists(atPath: paths.projectDirectory(project.id).appending(path: "sessions.json").path))
    }

    @Test func savingASessionAgainReplacesIt() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url)
        try paths.createDirectories()
        let project = Project(id: ProjectID(host: Self.host, local: "p1"), name: "snout", path: "/x/snout", isGitRepository: false)
        let store = StateStore(paths: paths)
        try await store.save(project)
        var session = makeSession("a", project: project.id, at: 1)
        try await store.save(session)
        session.status = .archived
        try await store.save(session)
        #expect(await store.session(session.id)?.status == .archived)
        #expect(await store.sessions(in: project.id).count == 1)
    }

    @Test func loadingAnEmptyRootIsFine() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let store = StateStore(paths: PercolatorPaths(root: temp.url.appending(path: "nothing-here")))
        try await store.load()
        #expect(await store.projects.isEmpty)
    }
}
