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

    func makeStore() throws -> (TempDir, PercolatorPaths, StateStore) {
        let temp = try TempDir()
        let paths = PercolatorPaths(root: temp.url)
        try paths.createDirectories()
        return (temp, paths, StateStore(paths: paths))
    }

    func makeProject(_ local: String) -> Project {
        Project(id: ProjectID(host: Self.host, local: local), name: local, path: "/x/\(local)", isGitRepository: false)
    }

    @Test func filesAreVersioned() async throws {
        let (temp, paths, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.save(project)
        try await store.save(makeSession("a", project: project.id, at: 1))
        for name in ["project.json", "sessions.json"] {
            let data = try Data(contentsOf: paths.projectDirectory(project.id).appending(path: name))
            let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            #expect(object?["version"] as? Int == StateStore.schemaVersion)
        }
    }

    @Test func corruptProjectFileIsQuarantinedAndTheRestLoads() async throws {
        let (temp, paths, store) = try makeStore()
        defer { temp.remove() }
        let good = makeProject("good")
        let bad = makeProject("bad")
        try await store.save(good)
        try await store.save(bad)
        let badDirectory = paths.projectDirectory(bad.id)
        try Data("garbage".utf8).write(to: badDirectory.appending(path: "project.json"))

        let reloaded = StateStore(paths: paths)
        let issues = try await reloaded.load()
        #expect(await reloaded.projects == [good])
        #expect(issues.count == 1)
        let names = try FileManager.default.contentsOfDirectory(atPath: badDirectory.path)
        #expect(!names.contains("project.json"))
        #expect(names.contains { $0.hasPrefix("project.json.corrupt-") })
    }

    @Test func corruptSessionsFileKeepsTheProject() async throws {
        let (temp, paths, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.save(project)
        try await store.save(makeSession("a", project: project.id, at: 1))
        try Data("{".utf8).write(to: paths.projectDirectory(project.id).appending(path: "sessions.json"))

        let reloaded = StateStore(paths: paths)
        let issues = try await reloaded.load()
        #expect(await reloaded.projects == [project])
        #expect(await reloaded.sessions(in: project.id).isEmpty)
        #expect(issues.count == 1)
    }

    @Test func newerSessionsFileSkipsItsProject() async throws {
        let (temp, paths, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.save(project)
        let file = paths.projectDirectory(project.id).appending(path: "sessions.json")
        let newer = #"{"version": 99, "sessions": []}"#
        try Data(newer.utf8).write(to: file)

        let reloaded = StateStore(paths: paths)
        let issues = try await reloaded.load()
        // Not loading the project means no later save can overwrite the newer file.
        #expect(await reloaded.projects.isEmpty)
        #expect(issues.count == 2)
        #expect(try String(contentsOf: file, encoding: .utf8) == newer)
    }

    @Test func newerSchemaIsSkippedAndLeftAlone() async throws {
        let (temp, paths, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.save(project)
        let file = paths.projectDirectory(project.id).appending(path: "project.json")
        let newer = #"{"version": 99, "project": {"future": true}}"#
        try Data(newer.utf8).write(to: file)

        let reloaded = StateStore(paths: paths)
        let issues = try await reloaded.load()
        #expect(await reloaded.projects.isEmpty)
        #expect(issues.count == 1)
        #expect(try String(contentsOf: file, encoding: .utf8) == newer)
    }

    @Test func sessionsOfAnotherProjectAreSkipped() async throws {
        let (temp, paths, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        let other = makeProject("p2")
        try await store.save(project)
        try await store.save(other)
        try await store.save(makeSession("a", project: other.id, at: 1))
        // Plant p2's sessions file in p1's directory.
        try FileManager.default.copyItem(
            at: paths.projectDirectory(other.id).appending(path: "sessions.json"),
            to: paths.projectDirectory(project.id).appending(path: "sessions.json")
        )
        let reloaded = StateStore(paths: paths)
        let issues = try await reloaded.load()
        #expect(await reloaded.sessions(in: project.id).isEmpty)
        #expect(await reloaded.sessions(in: other.id).count == 1)
        #expect(issues.count == 1)
    }

    @Test func savingASessionOfAnUnknownProjectThrows() async throws {
        let (temp, _, store) = try makeStore()
        defer { temp.remove() }
        let session = makeSession("a", project: ProjectID(host: Self.host, local: "nope"), at: 1)
        await #expect(throws: StateError.unknownProject(session.projectID)) { try await store.save(session) }
        #expect(await store.session(session.id) == nil)
    }

    @Test func failedWriteLeavesMemoryUnchanged() async throws {
        let (temp, paths, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.save(project)
        let directory = paths.projectDirectory(project.id)
        #expect(chmod(directory.path, 0o500) == 0)
        defer { chmod(directory.path, 0o700) }
        let session = makeSession("a", project: project.id, at: 1)
        await #expect(throws: (any Error).self) { try await store.save(session) }
        #expect(await store.session(session.id) == nil)
    }
}
