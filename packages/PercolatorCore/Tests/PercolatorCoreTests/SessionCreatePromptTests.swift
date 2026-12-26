import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Captures every `start` call; the session is created before it is called.
actor RecordingNamer: SessionNaming {
    struct Call: Equatable {
        var session: SessionID
        var prompt: String
        var match: ReferenceMatch?
        var renameBranch: Bool
    }

    private(set) var calls: [Call] = []
    /// The prompts agents were to be named from (#1621).
    private(set) var agentPrompts: [String] = []

    func start(session: SessionID, prompt: String, match: ReferenceMatch?, renameBranch: Bool) async {
        calls.append(Call(session: session, prompt: prompt, match: match, renameBranch: renameBranch))
    }

    func start(agent: AgentID, prompt: String) async { agentPrompts.append(prompt) }
}

@Suite(.timeLimit(.minutes(1))) struct SessionCreatePromptTests {
    private static let issueReference = ##"{"pattern": "(?:^/\\S+\\s+|#)(?<id>\\d+)\\b", "label": "#{id}"}"##

    private func project(_ f: ManagerFixture, namer: RecordingNamer? = nil) async throws -> Project {
        if let namer { await f.manager.setNamer(namer) }
        return try await f.manager.addProject(path: f.repo.path)
    }

    private func writeLocalConfig(_ json: String, in f: ManagerFixture) throws {
        try json.write(to: f.repo.appending(path: ".percolator.local.json"), atomically: true, encoding: .utf8)
    }

    private func create(
        _ f: ManagerFixture, _ project: Project, name: String = "", prompt: String? = nil,
        workspace: WorkspaceRequest? = nil, autoName: Bool? = nil
    ) async throws -> SessionCreated {
        try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: name, workspace: workspace, prompt: prompt, autoName: autoName)
        )
    }

    private func preview(_ f: ManagerFixture, _ project: Project, name: String = "", prompt: String?, workspace: WorkspaceRequest? = nil) async throws -> WorkspacePreview {
        try await f.manager.previewWorkspace(SessionPreviewParams(projectID: project.id, name: name, workspace: workspace, prompt: prompt))
    }

    private func branchOf(_ session: Session) -> String? {
        guard case let .worktree(_, branch, _, _) = session.workspace else { return nil }
        return branch
    }

    private func pathOf(_ session: Session) -> String? {
        guard case let .worktree(path, _, _, _) = session.workspace else { return nil }
        return path
    }

    private func worktreeDirectory(_ f: ManagerFixture, _ name: String) -> URL {
        f.paths.worktreesRoot.appending(path: "snout/\(name)", directoryHint: .isDirectory)
    }

    private func branchExists(_ f: ManagerFixture, _ branch: String) async throws -> Bool {
        try await WorktreeService().branchExists(repository: f.repo, branch: branch)
    }

    private func expectCode(_ code: ProtocolError.Code, _ body: () async throws -> SessionCreated) async -> ProtocolError? {
        do {
            let created = try await body()
            Issue.record("expected \(code), got \(created.session.name)")
            return nil
        } catch let error as ProtocolError {
            #expect(error.code == code, "\(error.message)")
            return error
        } catch {
            Issue.record("expected a ProtocolError, got \(error)")
            return nil
        }
    }

    /// Nothing but the project's own checkout: no extra worktree registered, no directory under the worktree root.
    private func expectNoWorktreeLeft(_ f: ManagerFixture) async throws {
        let list = try await WorktreeService().list(repository: f.repo)
        #expect(list.count == 1)
        let root = f.paths.worktreesRoot.appending(path: "snout", directoryHint: .isDirectory)
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        #expect(entries.isEmpty, "left behind: \(entries)")
    }

    /// Waits until the fake saw `text` as a prompt, then stops the session's agents.
    private func finishTurn(_ f: ManagerFixture, _ session: Session, prompt text: String) async throws {
        #expect(try await f.fake.waitForStdinLine(containing: text) != nil)
        await f.agents.stop(session.agents.map(\.id))
    }

    // MARK: Prompt and name

    @Test(.timeLimit(.minutes(1)))
    func aPromptOnlySessionIsNamedFromItsExcerptAndGetsThePrompt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let namer = RecordingNamer()
        let project = try await project(f, namer: namer)
        try f.fake.enqueue(FakeLine.textTurn(reply: "On it"))

        let created = try await create(f, project, prompt: "Fix the flaky sync")
        #expect(created.promptError == nil)
        #expect(created.session.name == "Fix the flaky sync")
        #expect(branchOf(created.session) == "fix-the-flaky-sync")
        #expect(created.session.namePending == true)
        let stored = try #require(await f.store.session(created.session.id))
        #expect(stored.namePending == true)
        #expect(stored.agents[0].conversationID != nil)
        #expect(await namer.calls == [RecordingNamer.Call(session: created.session.id, prompt: "Fix the flaky sync", match: nil, renameBranch: true)])
        try await finishTurn(f, created.session, prompt: "Fix the flaky sync")
    }

    @Test func aNameOnlySessionSendsNoPromptAndIsNotAutoNamed() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let namer = RecordingNamer()
        let project = try await project(f, namer: namer)

        let created = try await create(f, project, name: "Fix Sync")
        #expect(created.promptError == nil)
        #expect(created.session.name == "Fix Sync")
        #expect(branchOf(created.session) == "fix-sync")
        #expect(created.session.namePending == nil)
        #expect(created.session.agents[0].conversationID == nil)
        #expect(await namer.calls.isEmpty)
        #expect(f.fake.launches().isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aTypedNameIsKeptAndThePromptStillSent() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let namer = RecordingNamer()
        let project = try await project(f, namer: namer)
        try f.fake.enqueue(FakeLine.textTurn(reply: "On it"))

        let created = try await create(f, project, name: "  Mine  ", prompt: "Fix the flaky sync")
        #expect(created.promptError == nil)
        #expect(created.session.name == "Mine")
        #expect(branchOf(created.session) == "mine")
        #expect(created.session.namePending == nil)
        #expect(await namer.calls.isEmpty)
        try await finishTurn(f, created.session, prompt: "Fix the flaky sync")
    }

    @Test func neitherANameNorAPromptIsInvalidAndLeavesNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let namer = RecordingNamer()
        let project = try await project(f, namer: namer)

        for (name, prompt) in [("", nil), ("", ""), ("  \n ", " \t\n"), ("   ", nil)] as [(String, String?)] {
            let error = await expectCode(.invalidRequest) { try await create(f, project, name: name, prompt: prompt) }
            #expect(error?.message == "Session name and prompt are empty")
        }
        // An existing branch is named after the branch instead (#612, `BranchFallbackNameTests`).
        for workspace in [WorkspaceRequest.root, .newWorktree(branch: "b", baseRef: nil)] {
            _ = await expectCode(.invalidRequest) { try await create(f, project, prompt: "  ", workspace: workspace) }
        }
        try await expectNoWorktreeLeft(f)
        #expect(await f.allSessions().isEmpty)
        #expect(await namer.calls.isEmpty)
        #expect(f.fake.launches().isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aWhitespaceOnlyNameWithAPromptIsNamedFromThePrompt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let namer = RecordingNamer()
        let project = try await project(f, namer: namer)
        try f.fake.enqueue(FakeLine.textTurn(reply: "On it"))

        let created = try await create(f, project, name: " \n ", prompt: "\n\n  Add   a toggle  \nsecond line")
        #expect(created.session.name == "Add a toggle")
        #expect(branchOf(created.session) == "add-a-toggle")
        #expect(created.session.namePending == true)
        #expect(await namer.calls.count == 1)
        try await finishTurn(f, created.session, prompt: "second line")
    }

    @Test(.timeLimit(.minutes(1)))
    func aConfiguredReferenceNamesTheSessionAfterTheIssue() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try writeLocalConfig(#"{"sessions": {"autoName": {"references": [\#(Self.issueReference)]}}}"#, in: f)
        let namer = RecordingNamer()
        let project = try await project(f, namer: namer)
        try f.fake.enqueue(FakeLine.textTurn(reply: "On it"))

        let created = try await create(f, project, prompt: "/ptr:issue 209")
        #expect(created.session.name == "Issue #209")
        #expect(branchOf(created.session) == "209-issue")
        let calls = await namer.calls
        #expect(calls.count == 1)
        #expect(calls.first?.match?.id == "209")
        #expect(calls.first?.match?.label == "#209")
        #expect(calls.first?.renameBranch == true)
        try await finishTurn(f, created.session, prompt: "/ptr:issue 209")
    }

    @Test(.timeLimit(.minutes(1)))
    func aReferenceWithTextNamesTheSessionFromTheTextAndTheLabel() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try writeLocalConfig(#"{"sessions": {"autoName": {"references": [\#(Self.issueReference)]}}}"#, in: f)
        let project = try await project(f)
        try f.fake.enqueue(FakeLine.textTurn(reply: "On it"))

        let created = try await create(f, project, prompt: "fix #42 crash on launch")
        #expect(created.session.name == "fix crash on launch (#42)")
        #expect(branchOf(created.session) == "42-fix-crash-on-launch")
        try await finishTurn(f, created.session, prompt: "crash on launch")
    }

    /// No references configured: the built-in one (#582) makes `/cmd <n>` issue n.
    @Test(.timeLimit(.minutes(1)))
    func aSlashCommandWithAnIssueNumberUsesTheBuiltInReference() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let namer = RecordingNamer()
        let project = try await project(f, namer: namer)
        try f.fake.enqueue(FakeLine.textTurn(reply: "On it"))

        let created = try await create(f, project, prompt: "/ptr:issue 209")
        #expect(created.session.name == "Issue #209")
        #expect(branchOf(created.session) == "209-issue")
        #expect(await namer.calls.first?.match?.label == "#209")
        try await finishTurn(f, created.session, prompt: "/ptr:issue 209")
    }

    /// `references: []` turns the built-in one off.
    @Test(.timeLimit(.minutes(1)))
    func aSlashCommandWithoutAReferenceIsNamedInWords() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try writeLocalConfig(#"{"sessions": {"autoName": {"references": []}}}"#, in: f)
        let namer = RecordingNamer()
        let project = try await project(f, namer: namer)
        try f.fake.enqueue(FakeLine.textTurn(reply: "On it"))

        let created = try await create(f, project, prompt: "/ptr:issue 209")
        #expect(created.session.name == "Issue 209")
        #expect(branchOf(created.session) == "ptr-issue-209")
        #expect(await namer.calls.first?.match == nil)
        try await finishTurn(f, created.session, prompt: "/ptr:issue 209")
    }

    @Test(.timeLimit(.minutes(1)))
    func aPromptWithNoSluggableTextFallsBackToTheSessionSlug() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await project(f)
        try f.fake.enqueue(FakeLine.textTurn(reply: "On it"))

        let created = try await create(f, project, prompt: "🙂 🎉")
        #expect(created.session.name == "🙂 🎉")
        #expect(branchOf(created.session) == "session")
        try await finishTurn(f, created.session, prompt: "🙂")
    }

    @Test(.timeLimit(.minutes(1)))
    func autoNameOffSkipsTheNamerButKeepsThePlaceholder() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let namer = RecordingNamer()
        let project = try await project(f, namer: namer)
        try f.fake.enqueue(FakeLine.textTurn(reply: "On it"))

        let created = try await create(f, project, prompt: "Fix the flaky sync", autoName: false)
        #expect(created.session.name == "Fix the flaky sync")
        #expect(created.session.namePending == nil)
        #expect(await namer.calls.isEmpty)
        try await finishTurn(f, created.session, prompt: "Fix the flaky sync")
    }

    @Test(.timeLimit(.minutes(1)))
    func theConfigDecidesAutoNamingUnlessTheRequestSays() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try writeLocalConfig(#"{"sessions": {"autoName": {"enabled": false}}}"#, in: f)
        let namer = RecordingNamer()
        let project = try await project(f, namer: namer)
        try f.fake.enqueue(FakeLine.textTurn(reply: "One"))
        try f.fake.enqueue(FakeLine.textTurn(reply: "Two"))

        let off = try await create(f, project, prompt: "first thing")
        #expect(off.session.namePending == nil)
        #expect(await namer.calls.isEmpty)
        let on = try await create(f, project, prompt: "second thing", autoName: true)
        #expect(on.session.namePending == true)
        #expect(await namer.calls.map(\.session) == [on.session.id])
        try await finishTurn(f, off.session, prompt: "first thing")
        try await finishTurn(f, on.session, prompt: "second thing")
    }

    @Test(.timeLimit(.minutes(1)))
    func aPromptThatCannotStartIsReportedAndTheSessionKept() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        // Found (so the create accepts Claude) but unrunnable: the first turn's launch fails.
        try ManagerFixture.writeConfig(paths: f.paths, fake: f.fake, claudeHome: f.claudeHome, binaryPath: try f.unrunnableBinary())
        let namer = RecordingNamer()
        let project = try await project(f, namer: namer)

        let created = try await create(f, project, prompt: "Fix the flaky sync")
        let error = try #require(created.promptError)
        #expect(error.code == .launchFailed)
        let stored = try #require(await f.store.session(created.session.id))
        #expect(stored.name == "Fix the flaky sync")
        #expect(stored.namePending == true)
        #expect(stored.agents[0].lastExit?.reason == .launchFailed)
        #expect(created.session == stored)
        let path = try #require(pathOf(stored))
        #expect(FileManager.default.fileExists(atPath: path))
        // The name still comes from the prompt even though its turn didn't start.
        #expect(await namer.calls.map(\.renameBranch) == [true])
    }

    @Test(.timeLimit(.minutes(1)))
    func aTypedBranchIsNeverRenamedByTheNamer() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let namer = RecordingNamer()
        let project = try await project(f, namer: namer)
        try f.fake.enqueue(FakeLine.textTurn(reply: "On it"))

        let created = try await create(f, project, prompt: "Fix the flaky sync", workspace: .newWorktree(branch: "feature/mine", baseRef: nil))
        #expect(branchOf(created.session) == "feature/mine")
        #expect(pathOf(created.session).map { URL(fileURLWithPath: $0).lastPathComponent } == "fix-the-flaky-sync")
        #expect(await namer.calls.map(\.renameBranch) == [false])
        try await finishTurn(f, created.session, prompt: "Fix the flaky sync")
    }

    @Test(.timeLimit(.minutes(1)))
    func aRootSessionIsNamedButHasNoBranchToRename() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let namer = RecordingNamer()
        let project = try await project(f, namer: namer)
        try f.fake.enqueue(FakeLine.textTurn(reply: "On it"))

        let created = try await create(f, project, prompt: "Fix the flaky sync", workspace: .root)
        #expect(created.session.workspace == .root)
        #expect(created.session.namePending == true)
        #expect(await namer.calls.map(\.renameBranch) == [false])
        try await finishTurn(f, created.session, prompt: "Fix the flaky sync")
    }

    @Test(.timeLimit(.minutes(1)))
    func aSecondSessionFromTheSamePromptGetsASuffixedSlug() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await project(f)
        try f.fake.enqueue(FakeLine.textTurn(reply: "One"))
        try f.fake.enqueue(FakeLine.textTurn(reply: "Two"))

        let first = try await create(f, project, prompt: "Fix the flaky sync")
        let second = try await create(f, project, prompt: "Fix the flaky sync")
        #expect(first.session.name == second.session.name)
        #expect(branchOf(first.session) == "fix-the-flaky-sync")
        #expect(branchOf(second.session) == "fix-the-flaky-sync-2")
        #expect(pathOf(second.session) == worktreeDirectory(f, "fix-the-flaky-sync-2").canonicalized.path)
        await f.agents.stop(first.session.agents.map(\.id) + second.session.agents.map(\.id))
    }

    @Test(.timeLimit(.minutes(1)))
    func concurrentCreatesFromTheSamePromptGetDistinctWorktrees() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await project(f)
        for _ in 0 ..< 3 { try f.fake.enqueue(FakeLine.textTurn(reply: "Hi")) }

        async let a = create(f, project, prompt: "Fix the flaky sync")
        async let b = create(f, project, prompt: "Fix the flaky sync")
        async let c = create(f, project, prompt: "Fix the flaky sync")
        let all = try await [a, b, c]
        #expect(Set(all.compactMap { branchOf($0.session) }) == ["fix-the-flaky-sync", "fix-the-flaky-sync-2", "fix-the-flaky-sync-3"])
        #expect(Set(all.compactMap { pathOf($0.session) }).count == 3)
        #expect(all.allSatisfy { $0.promptError == nil })
        await f.agents.stop(all.flatMap { $0.session.agents.map(\.id) })
    }

    @Test(.timeLimit(.minutes(1)))
    func withoutANamerAPromptOnlySessionIsStillCreated() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await project(f)
        try f.fake.enqueue(FakeLine.textTurn(reply: "On it"))

        let created = try await create(f, project, prompt: "Fix the flaky sync")
        #expect(created.promptError == nil)
        // No namer (as a daemon with `PERCOLATOR_AUTONAME=0`): nothing will ever name it, so nothing is pending.
        #expect(created.session.namePending == nil)
        #expect(created.session.name == "Fix the flaky sync")
        try await finishTurn(f, created.session, prompt: "Fix the flaky sync")
    }

    @Test(.timeLimit(.minutes(1)))
    func namePendingIsPersisted() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await project(f, namer: RecordingNamer())
        try f.fake.enqueue(FakeLine.textTurn(reply: "On it"))
        let created = try await create(f, project, prompt: "Fix the flaky sync")
        try await finishTurn(f, created.session, prompt: "Fix the flaky sync")

        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        _ = try await reloaded.load()
        #expect(await reloaded.session(created.session.id)?.namePending == true)
    }

    // MARK: Existing branch

    @Test(.timeLimit(.minutes(1)))
    func anExistingBranchIsCheckedOutInANewWorktree() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        _ = try await Git().run(["branch", "feature/login"], in: f.repo)
        let namer = RecordingNamer()
        let project = try await project(f, namer: namer)
        try f.fake.enqueue(FakeLine.textTurn(reply: "On it"))

        let created = try await create(f, project, prompt: "Finish the login", workspace: .existingBranch(name: "feature/login"))
        let directory = worktreeDirectory(f, "feature-login").canonicalized.path
        #expect(created.session.workspace == .worktree(path: directory, branch: "feature/login", baseRef: nil, owned: true))
        #expect(try await WorktreeService().currentBranch(worktree: URL(fileURLWithPath: directory, isDirectory: true)) == "feature/login")
        #expect(created.session.name == "Finish the login")
        #expect(await namer.calls.map(\.renameBranch) == [false])
        try await finishTurn(f, created.session, prompt: "Finish the login")
    }

    @Test func anExistingBranchWhoseDirectoryIsTakenGetsASuffix() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        _ = try await Git().run(["branch", "login"], in: f.repo)
        try FileManager.default.createDirectory(at: worktreeDirectory(f, "login"), withIntermediateDirectories: true)
        let project = try await project(f)

        let previewed = try await preview(f, project, name: "Login", prompt: nil, workspace: .existingBranch(name: "login"))
        #expect(previewed == WorkspacePreview(kind: .worktree, branch: "login", directoryName: "login-2"))
        let created = try await create(f, project, name: "Login", workspace: .existingBranch(name: "login"))
        #expect(pathOf(created.session) == worktreeDirectory(f, "login-2").canonicalized.path)
        #expect(branchOf(created.session) == "login")
    }

    @Test func anExistingBranchCheckedOutElsewhereIsRefusedAndLeavesNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await project(f)

        let error = await expectCode(.branchCheckedOut) { try await create(f, project, name: "Main", workspace: .existingBranch(name: "main")) }
        #expect(error?.message.contains("main") == true)
        try await expectNoWorktreeLeft(f)
        #expect(await f.allSessions().isEmpty)
        let previewError = await #expect(throws: ProtocolError.self) {
            try await preview(f, project, name: "Main", prompt: nil, workspace: .existingBranch(name: "main"))
        }
        #expect(previewError?.code == .branchCheckedOut)
    }

    @Test func anExistingBranchHeldByAnotherSessionIsRefused() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await project(f)
        let other = try await create(f, project, name: "Other")
        let branch = try #require(branchOf(other.session))

        _ = await expectCode(.branchCheckedOut) { try await create(f, project, name: "Again", workspace: .existingBranch(name: branch)) }
        let root = f.paths.worktreesRoot.appending(path: "snout", directoryHint: .isDirectory)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["other"])
        #expect(await f.allSessions().count == 1)
    }

    @Test func aMissingBranchIsInvalidAndLeavesNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await project(f)

        let error = await expectCode(.invalidRequest) { try await create(f, project, name: "Gone", workspace: .existingBranch(name: "nope")) }
        #expect(error?.message.contains("No branch") == true)
        try await expectNoWorktreeLeft(f)
        #expect(await f.allSessions().isEmpty)
    }

    @Test func anExistingBranchNeedsAGitProject() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let folder = f.temp.url.appending(path: "notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let project = try await f.manager.addProject(path: folder.path)
        _ = await expectCode(.invalidRequest) { try await create(f, project, name: "x", workspace: .existingBranch(name: "main")) }
    }

    @Test func archivingAnExistingBranchSessionKeepsTheBranch() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        _ = try await Git().run(["branch", "feature/login"], in: f.repo)
        let project = try await project(f)
        let created = try await create(f, project, name: "Login", workspace: .existingBranch(name: "feature/login"))
        let path = try #require(pathOf(created.session))

        let archived = try await f.manager.archiveSession(SessionArchiveParams(sessionID: created.session.id, removeWorktree: true, force: false))
        #expect(archived.status == .archived)
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(try await branchExists(f, "feature/login"))
    }

    @Test func renamingThenArchivingAnExistingBranchSessionKeepsTheRenamedBranch() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        _ = try await Git().run(["branch", "feature/login"], in: f.repo)
        let project = try await project(f)
        let created = try await create(f, project, name: "Login", workspace: .existingBranch(name: "feature/login"))

        let renamed = try await f.manager.renameSession(SessionRenameParams(sessionID: created.session.id, branch: "feature/sign-in"))
        guard case let .worktree(_, branch, baseRef, owned) = renamed.workspace else { Issue.record("expected a worktree"); return }
        #expect(branch == "feature/sign-in")
        #expect(baseRef == nil)
        #expect(owned)
        _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: created.session.id, removeWorktree: true, force: true))
        #expect(try await branchExists(f, "feature/sign-in"))
    }

    @Test func archivingAnOrdinaryWorktreeSessionStillDeletesItsBranch() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await project(f)
        let created = try await create(f, project, name: "Temp")
        _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: created.session.id, removeWorktree: true, force: false))
        await f.manager.waitForWorktreeCleanups(project.id)
        #expect(try await branchExists(f, "temp") == false)
    }

    @Test func aFailedSaveOfAnExistingBranchSessionRemovesTheWorktreeButKeepsTheBranch() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        _ = try await Git().run(["branch", "feature/login"], in: f.repo)
        let project = try await project(f)
        try StateRows.failWrites(f.paths, of: "session")

        await #expect(throws: (any Error).self) {
            try await create(f, project, name: "Login", workspace: .existingBranch(name: "feature/login"))
        }
        try await expectNoWorktreeLeft(f)
        #expect(try await branchExists(f, "feature/login"))
        #expect(await f.allSessions().isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func theFirstPromptReachesClaudeExactlyAsTyped() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let namer = RecordingNamer()
        let project = try await project(f, namer: namer)
        try f.fake.enqueue(FakeLine.textTurn(reply: "On it"))

        let typed = "    indented line\n      more code\n"
        let created = try await create(f, project, prompt: typed)
        #expect(created.session.name == "indented line")
        #expect(await namer.calls.map(\.prompt) == ["indented line\n      more code"])
        let line = try #require(try await f.fake.waitForStdinLine(containing: "indented line"))
        #expect(line.contains(#""content":"    indented line\n      more code\n""#), "\(line)")
        await f.agents.stop(created.session.agents.map(\.id))
    }

    @Test func archivingAnExistingBranchSessionWithItsOwnUnmergedCommitKeepsTheBranch() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        _ = try await Git().run(["branch", "feature/login"], in: f.repo)
        let project = try await project(f)
        let created = try await create(f, project, name: "Login", workspace: .existingBranch(name: "feature/login"))
        let worktree = URL(fileURLWithPath: try #require(pathOf(created.session)), isDirectory: true)
        try "work".write(to: worktree.appending(path: "work.txt"), atomically: true, encoding: .utf8)
        _ = try await Git().run(["add", "work.txt"], in: worktree)
        _ = try await Git().run(["-c", "user.name=T", "-c", "user.email=t@example.com", "commit", "-q", "-m", "work"], in: worktree)
        let tip = try await Git().run(["rev-parse", "feature/login"], in: f.repo)
        #expect(try await WorktreeService().isBranchMerged(repository: f.repo, branch: "feature/login") == false)

        let archived = try await f.manager.archiveSession(SessionArchiveParams(sessionID: created.session.id, removeWorktree: true, force: false))
        #expect(archived.status == .archived)
        #expect(!FileManager.default.fileExists(atPath: worktree.path))
        #expect(try await Git().run(["rev-parse", "feature/login"], in: f.repo) == tip)
    }

    @Test func archivingAnExistingBranchSessionWithUncommittedChangesIsRefused() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        _ = try await Git().run(["branch", "feature/login"], in: f.repo)
        let project = try await project(f)
        let created = try await create(f, project, name: "Login", workspace: .existingBranch(name: "feature/login"))
        let worktree = URL(fileURLWithPath: try #require(pathOf(created.session)), isDirectory: true)
        try "draft".write(to: worktree.appending(path: "draft.txt"), atomically: true, encoding: .utf8)

        let error = await #expect(throws: ProtocolError.self) {
            try await f.manager.archiveSession(SessionArchiveParams(sessionID: created.session.id, removeWorktree: true, force: false))
        }
        #expect(error?.code == .workspaceDirty)
        #expect(await f.store.session(created.session.id)?.status != .archived)
        #expect(FileManager.default.fileExists(atPath: worktree.appending(path: "draft.txt").path))
        #expect(try await branchExists(f, "feature/login"))
    }

    @Test func aBranchCheckedOutBetweenPlanningAndTheCheckoutIsRefusedAndLeavesNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        _ = try await Git().run(["branch", "feature/login"], in: f.repo)
        let project = try await project(f)
        let elsewhere = f.temp.url.appending(path: "elsewhere", directoryHint: .isDirectory)
        // Someone else's stale registration (its folder is gone) must survive the failed checkout's cleanup.
        _ = try await Git().run(["branch", "other"], in: f.repo)
        let stale = f.temp.url.appending(path: "stale", directoryHint: .isDirectory)
        _ = try await Git().run(["worktree", "add", stale.path, "other"], in: f.repo)
        try FileManager.default.removeItem(at: stale)
        let repo = f.repo
        await f.manager.setBeforeWorktreeAddForTesting { _ in
            _ = try? await Git().run(["worktree", "add", elsewhere.path, "feature/login"], in: repo)
        }

        let error = await expectCode(.branchCheckedOut) { try await create(f, project, name: "Login", workspace: .existingBranch(name: "feature/login")) }
        #expect(error != nil)
        #expect(!FileManager.default.fileExists(atPath: worktreeDirectory(f, "feature-login").path))
        let root = f.paths.worktreesRoot.appending(path: "snout", directoryHint: .isDirectory)
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).isEmpty)
        #expect(await f.allSessions().isEmpty)
        // The other checkout is someone else's: cleanup left it registered and on its branch.
        let list = try await WorktreeService().list(repository: f.repo)
        #expect(list.contains { $0.branch == "feature/login" && URL(fileURLWithPath: $0.path).lastPathComponent == "elsewhere" })
        #expect(list.contains { $0.branch == "other" && URL(fileURLWithPath: $0.path).lastPathComponent == "stale" })
        #expect(try await branchExists(f, "feature/login"))
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedCreateReleasesTheProjectForTheNextOne() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await project(f)
        _ = await expectCode(.invalidRequest) { try await create(f, project, name: "Gone", workspace: .existingBranch(name: "nope")) }
        _ = await expectCode(.branchCheckedOut) { try await create(f, project, name: "Main", workspace: .existingBranch(name: "main")) }
        let created = try await create(f, project, name: "Next")
        #expect(branchOf(created.session) == "next")
    }

    @Test func anExistingBranchSkipsADirectoryGitStillHasRegistered() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        _ = try await Git().run(["branch", "login"], in: f.repo)
        _ = try await Git().run(["branch", "other"], in: f.repo)
        let stale = worktreeDirectory(f, "login")
        try FileManager.default.createDirectory(at: stale.deletingLastPathComponent(), withIntermediateDirectories: true)
        _ = try await Git().run(["worktree", "add", stale.path, "other"], in: f.repo)
        try FileManager.default.removeItem(at: stale)
        let project = try await project(f)

        let previewed = try await preview(f, project, name: "Login", prompt: nil, workspace: .existingBranch(name: "login"))
        #expect(previewed.directoryName == "login-2")
        let created = try await create(f, project, name: "Login", workspace: .existingBranch(name: "login"))
        #expect(pathOf(created.session) == worktreeDirectory(f, "login-2").canonicalized.path)
    }

    @Test func anExistingBranchGivesUpAfterTheSuffixCap() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        _ = try await Git().run(["branch", "login"], in: f.repo)
        for name in ["login", "login-2"] {
            try FileManager.default.createDirectory(at: worktreeDirectory(f, name), withIntermediateDirectories: true)
        }
        let project = try await project(f)
        await f.manager.setMaxBranchSuffixForTesting(2)

        let error = await expectCode(.invalidRequest) { try await create(f, project, name: "Login", workspace: .existingBranch(name: "login")) }
        #expect(error?.message.contains("login-2") == true)
        #expect(!FileManager.default.fileExists(atPath: worktreeDirectory(f, "login-3").path))
        #expect(await f.allSessions().isEmpty)
    }

    // MARK: Preview

    @Test func aPromptOnlyPreviewNamesTheSessionLikeCreate() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await project(f)
        try f.fake.enqueue(FakeLine.textTurn(reply: "On it"))

        let previewed = try await preview(f, project, prompt: "Fix the flaky sync")
        #expect(previewed == WorkspacePreview(
            kind: .worktree, branch: "fix-the-flaky-sync", directoryName: "fix-the-flaky-sync", name: "Fix the flaky sync", autoNamed: true
        ))
        let created = try await create(f, project, prompt: "Fix the flaky sync")
        #expect(created.session.name == previewed.name)
        #expect(branchOf(created.session) == previewed.branch)
        #expect(pathOf(created.session).map { URL(fileURLWithPath: $0).lastPathComponent } == previewed.directoryName)
        try await finishTurn(f, created.session, prompt: "Fix the flaky sync")
    }

    @Test func aPreviewWithAReferenceMatchesCreate() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try writeLocalConfig(#"{"sessions": {"autoName": {"enabled": false, "references": [\#(Self.issueReference)]}}}"#, in: f)
        let project = try await project(f)

        let previewed = try await preview(f, project, prompt: "/ptr:issue 209")
        #expect(previewed == WorkspacePreview(kind: .worktree, branch: "209-issue", directoryName: "209-issue", name: "Issue #209", autoNamed: false))
    }

    @Test func aTypedNamePreviewsWithoutAPlaceholderName() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await project(f)

        let previewed = try await preview(f, project, name: "Fix Sync", prompt: "something else")
        #expect(previewed == WorkspacePreview(kind: .worktree, branch: "fix-sync", directoryName: "fix-sync", name: nil, autoNamed: false))
        let rootPreview = try await preview(f, project, prompt: "Fix it", workspace: .root)
        #expect(rootPreview == WorkspacePreview(kind: .root, name: "Fix it", autoNamed: true))
    }

    @Test func anExistingBranchPreviewEchoesTheBranch() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        _ = try await Git().run(["branch", "feature/login"], in: f.repo)
        let project = try await project(f)

        let previewed = try await preview(f, project, prompt: "Finish the login", workspace: .existingBranch(name: "feature/login"))
        #expect(previewed == WorkspacePreview(
            kind: .worktree, branch: "feature/login", directoryName: "feature-login", name: "Finish the login", autoNamed: true
        ))
        let missing = await #expect(throws: ProtocolError.self) {
            try await preview(f, project, prompt: "x", workspace: .existingBranch(name: "nope"))
        }
        #expect(missing?.code == .invalidRequest)
        try await expectNoWorktreeLeft(f)
    }
}
