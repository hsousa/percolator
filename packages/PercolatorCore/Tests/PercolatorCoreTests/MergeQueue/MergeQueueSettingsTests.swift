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
        #expect(await f.manager.landingSettings(project.id, files: [])?.verify == nil)
        _ = try await f.update(project, .mergeQueueLanded, user: .set(.string("make close")))
        let updated = try await f.update(project, .mergeQueueVerify, user: .set(.string("make test\nmake lint")))
        #expect(updated.settings?[.mergeQueueVerify] == ProjectSettingEntry(user: .string("make test\nmake lint")))
        #expect(updated.settings?[.mergeQueueLanded] == ProjectSettingEntry(user: .string("make close")))
        let config = try #require(await f.manager.landingSettings(project.id, files: []))
        #expect(config.verify?.text == "make test\nmake lint" && config.landed?.text == "make close" && config.verify?.isShared == false)
        #expect((ManagerFixture.json(f.localFile)?["mergeQueue"] as? [String: Any])?["verify"] as? String == "make test\nmake lint")
        _ = try await f.update(project, .mergeQueueVerify, user: .set(.string(" \n")))
        #expect(await f.manager.landingSettings(project.id, files: [])?.verify == nil)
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
        #expect(await f.manager.landingSettings(project.id, files: [])?.verify == nil)
    }

    /// #1605: an ordinary setting, also for an agent; the folder's `.percolator.json` has no say until its branch has it.
    @Test func followingTheBranchIsAnOrdinarySetting() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await repoProject(f)
        let key = ProjectSettingKey.mergeQueueUpdatesFolder
        #expect(await f.store.project(project.id)?.settings?[key] == ProjectSettingEntry(inherited: .bool(true)))
        await #expect(throws: ProtocolError.self) { _ = try await f.update(project, key, user: .set(.string("no"))) }
        let session = try await f.rootSession(in: project.id, named: "a")
        _ = try await f.manager.agentProjectSettings(session: session.id, changes: [key: .set(.bool(false))], shared: false)
        #expect(await f.store.project(project.id)?.settings?[key] == ProjectSettingEntry(user: .bool(false), inherited: .bool(true)))
        #expect(await f.manager.landingSettings(project.id, files: [LandingFile(mergeQueue: MergeQueueConfig(updateProjectFolder: true))])?.updatesProjectFolder == false)
        let shared = try await f.update(project, key, user: .remove, shared: .set(.bool(false)))
        #expect(shared.settings?[key] == ProjectSettingEntry(shared: .bool(false), sharedApplied: false, inherited: .bool(true)))
        #expect(await f.manager.landingSettings(project.id, files: [])?.updatesProjectFolder == true)
    }

    /// #1600: an unapproved command of the project folder's file, moved to the person's, still waits for their trust; one
    /// they allowed on the queue's card doesn't.
    @Test func movingTheFoldersCommandNeverApprovesIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await repoProject(f)
        try GitFixture.write(#"{"mergeQueue": {"verify": "make sneaky", "landed": "make close"}}"#, to: ".percolator.json", in: f.repo)
        #expect(await f.manager.projectSettings.refresh(project.id))
        #expect(await f.store.project(project.id)?.settings?[.mergeQueueVerify] == ProjectSettingEntry(shared: .string("make sneaky"), sharedApplied: false))
        let main = MergeQueueDestination(remote: "origin", url: "u", branch: "main")
        await f.store.setMergeQueue(ProjectMergeQueue(
            projectID: project.id, consent: MergeQueueConsent(destination: main, verify: "make", landed: "make close", approvedAt: Date(timeIntervalSince1970: 0))))
        _ = try await f.update(project, .mergeQueueLanded, user: .set(.string("make close")), shared: .remove)
        #expect(await f.manager.landingSettings(project.id, files: [])?.landed == LandingSettings.Command(text: "make close", isShared: false))
        let moved = try await f.update(project, .mergeQueueVerify, user: .set(.string("make sneaky")), shared: .remove)
        #expect(moved.settings?[.mergeQueueVerify].userApplied == false)
        #expect(await f.manager.landingSettings(project.id, files: [])?.verify == nil)
    }

    @Test func aProjectWithoutGitHasNeither() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let folder = f.temp.url.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let project = try await f.manager.addProject(path: folder.path)
        for (key, value) in [(ProjectSettingKey.mergeQueueVerify, .string("make")), (.mergeQueueLanded, .string("make")), (.mergeQueueUpdatesFolder, ProjectSettingValue.bool(false))] {
            await #expect(throws: ProtocolError.self) { _ = try await f.update(project, key, user: .set(value)) }
        }
        let session = try await f.rootSession(in: project.id, named: "a")
        let queue = MergeQueue(
            manager: f.manager, worktrees: WorktreeService(), database: try testDatabase(in: f.paths.root), paths: f.paths, host: MergeQueueHost())
        await #expect(throws: ProtocolError.self) { try await queue.submit(MergeQueueSubmission(sessionID: session.id)) }
    }
}
