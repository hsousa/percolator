import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `mergeQueue.verify` and `mergeQueue.landed` as project settings (#1591): the person's write applies, an agent's waits for
/// their trust, and a project without git has neither.
@Suite(.timeLimit(.minutes(1))) struct MergeQueueSettingsTests {
    private func repoProject(_ f: ManagerFixture) async throws -> Project {
        try GitFixture.write(".percolator.local.json\n", to: ".gitignore", in: f.repo)
        try await GitFixture.commitAll("setup", in: f.repo)
        return try await f.manager.addProject(path: f.repo.path)
    }

    @Test func thePersonsCommandsApplyAndBlankRemovesThem() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await repoProject(f)
        #expect(await f.manager.mergeQueueConfig(project.id)?.verify == nil)
        _ = try await f.update(project, .mergeQueueLanded, user: .set(.string("make close")))
        let updated = try await f.update(project, .mergeQueueVerify, user: .set(.string("make test\nmake lint")))
        #expect(updated.settings?[.mergeQueueVerify] == ProjectSettingEntry(user: .string("make test\nmake lint")))
        #expect(updated.settings?[.mergeQueueLanded] == ProjectSettingEntry(user: .string("make close")))
        let config = try #require(await f.manager.mergeQueueConfig(project.id))
        #expect(config.verify == "make test\nmake lint" && config.landed == "make close")
        #expect((ManagerFixture.json(f.localFile)?["mergeQueue"] as? [String: Any])?["verify"] as? String == "make test\nmake lint")
        _ = try await f.update(project, .mergeQueueVerify, user: .set(.string(" \n")))
        #expect(await f.manager.mergeQueueConfig(project.id)?.verify == nil)
    }

    /// Withheld until the person trusts it: an agent can't choose what checks its own work.
    @Test func anAgentsCommandIsWithheld() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await repoProject(f)
        let session = try await f.rootSession(in: project.id, named: "a")
        let scope = ToolScope(sessionID: session.id, agentID: session.agents[0].id)
        let handler = RequestHandler(
            manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        let answer = await handler.handle(
            .projectSettings(ProjectSettingsParams(sessionID: session.id, changes: [.mergeQueueVerify: .set(.string("true"))])),
            connection: UUID(), isRemote: false, scope: scope)
        if case .failure(let error) = answer { Issue.record("\(error)") }
        #expect(await f.manager.mergeQueueConfig(project.id)?.verify == nil)
    }

    @Test func aProjectWithoutGitHasNeither() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let folder = f.temp.url.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let project = try await f.manager.addProject(path: folder.path)
        for key in [ProjectSettingKey.mergeQueueVerify, .mergeQueueLanded] {
            await #expect(throws: ProtocolError.self) { _ = try await f.update(project, key, user: .set(.string("make"))) }
        }
        let session = try await f.rootSession(in: project.id, named: "a")
        let queue = MergeQueue(
            manager: f.manager, worktrees: WorktreeService(), database: try testDatabase(in: f.paths.root), paths: f.paths, host: MergeQueueHost())
        await #expect(throws: ProtocolError.self) { try await queue.submit(MergeQueueSubmission(sessionID: session.id)) }
    }
}
