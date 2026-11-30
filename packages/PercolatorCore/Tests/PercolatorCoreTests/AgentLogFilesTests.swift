import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The file-era queue and task logs go when the store loads (#1002); the project's other files stay.
@Suite(.timeLimit(.minutes(1))) struct AgentLogFilesTests {
    @Test func loadingDeletesTheOldLogFoldersOfAStoredProject() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let project = f.paths.projectDirectory(session.projectID)
        for name in ["queue", "tasks", "attachments"] {
            try FileManager.default.createDirectory(at: project.appending(path: name), withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: project.appending(path: "\(name)/a.json"))
        }
        await f.store.flush()
        _ = try await StateStore(paths: f.paths, hub: EventHub()).load()
        #expect(!FileManager.default.fileExists(atPath: project.appending(path: "queue").path))
        #expect(!FileManager.default.fileExists(atPath: project.appending(path: "tasks").path))
        #expect(FileManager.default.fileExists(atPath: project.appending(path: "attachments/a.json").path))
    }

    @Test func aFolderThatCannotBeDeletedStopsNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let project = f.paths.projectDirectory(session.projectID)
        try FileManager.default.createDirectory(at: project.appending(path: "queue"), withIntermediateDirectories: true)
        await f.store.flush()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: project.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: project.path) }
        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        _ = try await reloaded.load()
        #expect(await reloaded.session(session.id) != nil)
        #expect(FileManager.default.fileExists(atPath: project.appending(path: "queue").path))
    }
}
