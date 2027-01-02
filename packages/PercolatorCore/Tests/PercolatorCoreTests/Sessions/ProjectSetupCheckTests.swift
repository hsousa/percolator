import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Saying when a project's setup may be out of date or is broken (#1731).
@Suite(.timeLimit(.minutes(1))) struct ProjectSetupCheckTests {
    private typealias Rig = ProjectSetupTests.Rig
    private typealias Chat = (session: SessionID, agent: AgentID)

    /// A project set up by its chat, which recorded a manifest, both lockfiles (one is there) and another tool's file.
    private func recorded(copy: [String] = []) async throws -> (Rig, Chat) {
        let rig = try await Rig.make(loginShell: URL(fileURLWithPath: "/bin/zsh"))
        for (path, text) in [("package.json", "{}"), ("package-lock.json", "1"), ("conductor.json", "a"), (".env", "S=1")] {
            try GitFixture.write(text, to: path, in: rig.f.repo)
        }
        let chat = try await rig.start()
        await rig.answer(chat)
        #expect(ProjectSetupTests.failure(await rig.save([.setupWait: .set(.bool(true)), .setupCopy: .set(.strings(copy))], chat.session, chat.agent)) == nil)
        #expect(ProjectSetupTests.failure(await record(rig, chat)) == nil)
        return (rig, chat)
    }

    private func record(
        _ rig: Rig, _ chat: Chat, _ files: [String]? = ["package.json", "package-lock.json", "pnpm-lock.yaml"], tool: [String]? = ["conductor.json"]
    ) async -> Response {
        await rig.tool(.projectRecordSetup(RecordSetupParams(sessionID: chat.session, files: files, toolFiles: tool)), chat.session, chat.agent)
    }

    private func setup(_ rig: Rig) async throws -> ProjectSetup { try #require(try await rig.stored().setup) }

    private func checked(_ rig: Rig) async throws -> ProjectSetup {
        await rig.f.manager.checkSetup(rig.project.id)
        return try await setup(rig)
    }

    private func replaceLockfile(_ rig: Rig) throws {
        try FileManager.default.removeItem(at: rig.f.repo.appending(path: "package-lock.json"))
        try GitFixture.write("2", to: "pnpm-lock.yaml", in: rig.f.repo)
    }

    private static let replaced = ProjectSetupFileChange(path: "package-lock.json", kind: .replaced, replacement: "pnpm-lock.yaml")

    // MARK: Out of date

    @Test func aReplacedLockfileIsNamedAndPutBackIsForgotten() async throws {
        let (rig, _) = try await recorded()
        #expect(try await checked(rig).change == nil)
        try replaceLockfile(rig)
        #expect(try await checked(rig).openChange?.files == [Self.replaced])
        try FileManager.default.removeItem(at: rig.f.repo.appending(path: "pnpm-lock.yaml"))
        try GitFixture.write("1", to: "package-lock.json", in: rig.f.repo)
        #expect(try await checked(rig).change == nil)
        await rig.finish()
    }

    @Test func anOrdinaryEditSaysNothingButAnotherToolsFileDoes() async throws {
        let (rig, _) = try await recorded()
        try GitFixture.write(#"{"dependencies":{"x":"1"}}"#, to: "package.json", in: rig.f.repo)
        try GitFixture.write("1 and x", to: "package-lock.json", in: rig.f.repo)
        #expect(try await checked(rig).change == nil)
        try GitFixture.write("b", to: "conductor.json", in: rig.f.repo)
        #expect(try await checked(rig).change?.files == [ProjectSetupFileChange(path: "conductor.json", kind: .changed)])
        await rig.finish()
    }

    @Test func aChangeInAWorktreeSaysNothing() async throws {
        let (rig, _) = try await recorded()
        try await GitFixture.commitAll("files", in: rig.f.repo)
        let session = try await rig.f.manager.createSession(SessionCreateParams(
            projectID: rig.project.id, name: "w", workspace: .newWorktree(branch: nil, baseRef: nil))).session
        let worktree = session.workspace(in: rig.project)
        try FileManager.default.removeItem(at: worktree.appending(path: "package-lock.json"))
        try GitFixture.write("b", to: "conductor.json", in: worktree)
        #expect(try await checked(rig).change == nil)
        #expect(!rig.f.manager.setupPaths.matches(rig.project.id, eventPath: worktree.canonicalized.appending(path: "conductor.json").path))
        #expect(rig.f.manager.setupPaths.matches(rig.project.id, eventPath: rig.f.repo.canonicalized.appending(path: "conductor.json").path))
        await rig.finish()
    }

    @Test func aDismissedChangeStaysHiddenUntilAnotherOne() async throws {
        let (rig, _) = try await recorded()
        try replaceLockfile(rig)
        let change = try #require(try await checked(rig).openChange)
        func dismiss(_ id: String) async { _ = await rig.person(.projectDismissSetupChange(DismissSetupChangeParams(projectID: rig.project.id, change: id))) }
        await dismiss("one that is gone")
        #expect(try await setup(rig).openChange == change, "what the person didn't see isn't dismissed")
        await dismiss(change.id)
        #expect(try await checked(rig).openChange == nil)
        await rig.f.store.flush()
        let reloaded = StateStore(paths: rig.f.paths, hub: EventHub())
        _ = try await reloaded.load()
        #expect(await reloaded.project(rig.project.id)?.setup?.openChange == nil)
        #expect(await reloaded.project(rig.project.id)?.setupRecord?.files?.count == 4)
        try GitFixture.write("b", to: "conductor.json", in: rig.f.repo)
        #expect(try await checked(rig).openChange?.files.count == 2)
        #expect(ProjectSetupTests.failure(await rig.person(.projectDismissSetupChange(
            DismissSetupChangeParams(projectID: ProjectID(host: ManagerFixture.host, local: "ghost"), change: "c"))))?.code == .notFound)
        await rig.finish()
    }

    @Test func settingsWithoutAListSayNothingAndNeitherDoesAProjectWithNoneLeft() async throws {
        let byHand = try await Rig.make()
        _ = try await byHand.f.manager.updateProjectSetting(
            UpdateProjectSettingParams(projectID: byHand.project.id, key: .setupWait, user: .set(.bool(true))))
        try GitFixture.write("1", to: "package-lock.json", in: byHand.f.repo)
        await byHand.f.manager.checkSetup(byHand.project.id)
        #expect(try await byHand.stored().setup == nil)
        await byHand.finish()

        let (rig, _) = try await recorded()
        try replaceLockfile(rig)
        #expect(try await checked(rig).change != nil)
        for key in [ProjectSettingKey.setupWait, .setupCopy] {
            _ = try await rig.f.manager.updateProjectSetting(UpdateProjectSettingParams(projectID: rig.project.id, key: key, user: .remove))
        }
        #expect(try await checked(rig).change == nil)
        await rig.finish()
    }

    /// An ejected disk isn't every file removed.
    @Test func aProjectFolderThatIsGoneChangesNothing() async throws {
        let (rig, _) = try await recorded(copy: [".env"])
        let away = rig.f.repo.deletingLastPathComponent().appending(path: "away")
        try FileManager.default.moveItem(at: rig.f.repo, to: away)
        let now = try await checked(rig)
        #expect(now.change == nil && now.missing == nil)
        try FileManager.default.moveItem(at: away, to: rig.f.repo)
        await rig.finish()
    }

    @Test func theProjectsWatcherNoticesAChange() async throws {
        let (rig, _) = try await recorded()
        let fake = FakeWatching()
        await rig.f.manager.startConfigWatcher(watching: fake)
        try replaceLockfile(rig)
        #expect(fake.fire(path: rig.f.repo.canonicalized.appending(path: "src/a.js").path) == 0)
        #expect(fake.fire(path: rig.f.repo.canonicalized.appending(path: "package-lock.json").path) == 1)
        #expect(await waitFor { await rig.f.store.project(rig.project.id)?.setup?.change?.files == [Self.replaced] })
        await rig.f.manager.stopConfigWatcher()
        await rig.finish()
    }

    /// A dismissed state that returns after the setup was recorded again is a new change.
    @Test func recordingAgainForgetsWhatWasDismissed() async throws {
        let (rig, chat) = try await recorded()
        try GitFixture.write("b", to: "conductor.json", in: rig.f.repo)
        let change = try #require(try await checked(rig).openChange)
        _ = await rig.person(.projectDismissSetupChange(DismissSetupChangeParams(projectID: rig.project.id, change: change.id)))
        try GitFixture.write("c", to: "conductor.json", in: rig.f.repo)
        #expect(ProjectSetupTests.failure(await record(rig, chat)) == nil)
        try GitFixture.write("b", to: "conductor.json", in: rig.f.repo)
        #expect(try await checked(rig).openChange?.id == change.id)
        await rig.finish()
    }

    @Test func aChangeTheChatWasntGivenIsntKept() async throws {
        let (rig, chat) = try await recorded()
        #expect(ProjectSetupTests.failure(await record(rig, chat, nil, tool: nil)) == nil, "nothing changed")
        try replaceLockfile(rig)
        #expect(try await checked(rig).openChange != nil)
        #expect(ProjectSetupTests.failure(await record(rig, chat, nil, tool: nil))?.code == .invalidRequest)
        #expect(try await setup(rig).openChange != nil)
        await rig.finish()
    }

    // MARK: Recording

    @Test func onlyAnAnsweredSetupChatRecordsPathsInsideTheProject() async throws {
        let (rig, chat) = try await recorded()
        for path in ["../x", "/etc/hosts", "", "~/x"] {
            #expect(ProjectSetupTests.failure(await record(rig, chat, [path]))?.code == .invalidRequest, "\(path)")
        }
        #expect(ProjectSetupTests.failure(await record(rig, chat, Array(repeating: "a", count: 101)))?.code == .invalidRequest)
        #expect(ProjectSetupTests.failure(await record(rig, chat, [String(repeating: "a", count: 1025)]))?.code == .invalidRequest)
        #expect(try await rig.stored().setupRecord?.files?.count == 4, "a refused list replaces nothing")
        let other = try await rig.f.rootSession(in: rig.project.id, named: "other")
        #expect(ProjectSetupTests.failure(await record(rig, (other.id, other.agents[0].id)))?.code == .permissionDenied)
        #expect(ProjectSetupTests.failure(await rig.person(.projectRecordSetup(RecordSetupParams(sessionID: chat.session))))?.code == .invalidRequest)
        // Percolator's own files change with every save.
        #expect(ProjectSetupTests.failure(await record(rig, chat, [".percolator.json", "./a//b"], tool: nil)) == nil)
        #expect(try await rig.stored().setupRecord?.files?.map(\.path) == ["a/b"])
        // One that can't be read isn't taken for one that isn't there.
        let secret = rig.f.repo.appending(path: "conductor.json")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: secret.path)
        #expect(ProjectSetupTests.failure(await record(rig, chat))?.code == .invalidRequest)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: secret.path)

        _ = try await rig.f.manager.closeAgent(AgentCloseParams(agentID: chat.agent, force: true))
        let fresh = try await rig.start()
        #expect(ProjectSetupTests.failure(await record(rig, fresh))?.code == .personRequired)
        await rig.finish()
    }

    // MARK: Broken

    private func create(_ rig: Rig, _ name: String) async throws -> Session {
        try await rig.f.manager.createSession(SessionCreateParams(
            projectID: rig.project.id, name: name, workspace: .newWorktree(branch: nil, baseRef: nil))).session
    }

    private func setCommand(_ rig: Rig, _ command: String) async throws {
        _ = try await rig.f.manager.updateProjectSetting(
            UpdateProjectSettingParams(projectID: rig.project.id, key: .setupCommand, user: .set(.string(command))))
    }

    private func failure(_ rig: Rig) async -> ProjectSetupFailure? { await rig.f.store.project(rig.project.id)?.setup?.failure }

    @Test func aFailedCommandIsSaidUntilSetupWorksAgain() async throws {
        let rig = try await Rig.make(loginShell: URL(fileURLWithPath: "/bin/zsh"))
        let command = #"[ -f "$PERCOLATOR_ROOT_PATH/build/ok" ] || exit 3"#
        try await setCommand(rig, command)
        let broken = try await create(rig, "Fix labels")
        #expect(await waitFor { await failure(rig) != nil })
        #expect(await failure(rig) == ProjectSetupFailure(command: command, session: "Fix labels", exitCode: 3))
        // Nothing dismisses it, and looking again doesn't either.
        _ = await rig.person(.projectDismissSetup(ProjectTarget(projectID: rig.project.id)))
        await rig.f.manager.checkSetup(rig.project.id)
        #expect(await failure(rig) != nil)
        try GitFixture.write("", to: "build/ok", in: rig.f.repo)
        _ = try await rig.f.manager.runSetup(SessionTarget(sessionID: broken.id))
        #expect(await waitFor { await failure(rig) == nil })
        // Run again in an old worktree and failing: says nothing of new ones.
        try FileManager.default.removeItem(at: rig.f.repo.appending(path: "build/ok"))
        _ = try await rig.f.manager.runSetup(SessionTarget(sessionID: broken.id))
        #expect(await waitFor { await rig.f.store.session(broken.id)?.terminals.contains { $0.exitCode == 3 && $0.state == .exited } == true })
        #expect(await staysFalse(for: .milliseconds(300)) { await failure(rig) != nil })
        await rig.finish()
    }

    @Test func aFailureEndsWithItsCommandOnceTheNewOneIsTrusted() async throws {
        let rig = try await Rig.make(loginShell: URL(fileURLWithPath: "/bin/zsh"))
        try await setCommand(rig, "exit 4")
        _ = try await create(rig, "a")
        #expect(await waitFor { await failure(rig)?.exitCode == 4 })
        try GitFixture.write(#"{"worktrees": {"setup": {"command": "true"}}}"#, to: ".percolator.local.json", in: rig.f.repo)
        await rig.f.manager.configFilesChanged(rig.project.id)
        await rig.f.manager.checkSetup(rig.project.id)
        #expect(await failure(rig) != nil, "nothing runs in its place yet")
        try await rig.trust()
        #expect(await waitFor { await failure(rig) == nil })
        await rig.finish()
    }

    @Test func aTestWhoseCommandWorksEndsAFailure() async throws {
        let rig = try await Rig.make(loginShell: URL(fileURLWithPath: "/bin/zsh"))
        let chat = try await rig.start()
        try await setCommand(rig, "true")
        // A copy that brings nothing isn't the command's trouble.
        _ = try await rig.f.manager.updateProjectSetting(
            UpdateProjectSettingParams(projectID: rig.project.id, key: .setupCopy, user: .set(.strings(["never.env"]))))
        await rig.f.manager.checkSetup(rig.project.id, outcome: .failed(ProjectSetupFailure(command: "true", session: "a", exitCode: 1)))
        #expect(await failure(rig) != nil)
        guard case .projectSetupTest(let test) = await rig.tool(.projectTestSetup(SessionTarget(sessionID: chat.session)), chat.session, chat.agent) else {
            Issue.record("not tested"); return
        }
        #expect(!test.passed && test.exitCode == 0)
        #expect(await failure(rig) == nil)
        await rig.finish()
    }

    /// A command that worked says nothing of another one, nor a stopped one, nor one in a checkout of earlier work.
    @Test func onlyItsOwnCommandsEndCounts() async throws {
        let rig = try await Rig.make()
        try await setCommand(rig, "new")
        let session = try await rig.f.rootSession(in: rig.project.id, named: "a")
        func note(_ command: String, _ code: Int32?, isNew: Bool = true) async {
            await rig.f.manager.noteSetupRun(SessionManager.SetupRun(
                terminal: TerminalID(host: ManagerFixture.host, local: "t"), command: command, hasNotices: false, session: session,
                project: rig.project.id, isNewWorktree: isNew), code: code)
        }
        for code in [nil, 129, 130, 143] as [Int32?] { await note("new", code) }
        await note("new", 1, isNew: false)
        #expect(await failure(rig) == nil)
        await note("new", 1)
        #expect(await failure(rig)?.exitCode == 1)
        await note("old", 0)
        #expect(await failure(rig) != nil)
        await note("new", 0, isNew: false)
        #expect(await failure(rig) == nil)
        await rig.finish()
    }

    /// An existing branch may be older than the setup.
    @Test func aFailureOnAnExistingBranchSaysNothing() async throws {
        let rig = try await Rig.make(loginShell: URL(fileURLWithPath: "/bin/zsh"))
        try await GitFixture.git(["branch", "old"], in: rig.f.repo)
        try await setCommand(rig, "exit 3")
        let session = try await rig.f.manager.createSession(SessionCreateParams(
            projectID: rig.project.id, name: "old", workspace: .existingBranch(name: "old"))).session
        #expect(await waitFor { await rig.f.store.session(session.id)?.terminals.contains { $0.exitCode == 3 } == true })
        #expect(await staysFalse(for: .milliseconds(300)) { await failure(rig) != nil })
        await rig.finish()
    }

    /// Half saved, or with conflict markers: what broke stays said, and what was copied stays known.
    @Test func aConfigThatCantBeReadChangesNothing() async throws {
        let (rig, _) = try await recorded(copy: [".env"])
        try await setCommand(rig, "false")
        await rig.f.manager.checkSetup(rig.project.id, outcome: .failed(ProjectSetupFailure(command: "false", session: "a", exitCode: 1)))
        try FileManager.default.removeItem(at: rig.f.repo.appending(path: ".env"))
        let before = try await checked(rig)
        #expect(before.failure != nil && before.missing == [".env"])
        let file = rig.f.repo.appending(path: ".percolator.local.json"), text = try Data(contentsOf: file)
        try Data("<<<<<<< ours".utf8).write(to: file)
        #expect(try await checked(rig) == before)
        try text.write(to: file)
        #expect(try await checked(rig) == before)
        await rig.finish()
    }

    @Test func aCopiedFileThatGoesMissingIsSaidUntilItIsBack() async throws {
        let (rig, _) = try await recorded(copy: [".env", "never.env", "build/*.local"])
        #expect(try await checked(rig).missing == nil, "what never matched isn't missing")
        try FileManager.default.removeItem(at: rig.f.repo.appending(path: ".env"))
        #expect(try await checked(rig).missing == [".env"])
        #expect(rig.f.manager.setupPaths.matches(rig.project.id, eventPath: rig.f.repo.canonicalized.appending(path: ".env").path))
        try GitFixture.write("S=2", to: ".env", in: rig.f.repo)
        #expect(try await checked(rig).missing == nil)
        // No longer copied: no longer missed.
        try FileManager.default.removeItem(at: rig.f.repo.appending(path: ".env"))
        #expect(try await checked(rig).missing == [".env"])
        _ = try await rig.f.manager.updateProjectSetting(
            UpdateProjectSettingParams(projectID: rig.project.id, key: .setupCopy, user: .remove))
        #expect(try await checked(rig).missing == nil)
        await rig.finish()
    }

    // MARK: The chat

    private func prompts(_ rig: Rig) -> [String] { rig.f.fake.userLines().filter { $0.contains("Review this project's Percolator setup.") } }

    @Test func theOpenChatHearsOfAChangeOnceAndMustAskAgain() async throws {
        let (rig, chat) = try await recorded()
        try replaceLockfile(rig)
        // The fake plays one turn per launch.
        await rig.f.agents.stop([chat.agent])
        try rig.f.fake.enqueue(FakeLine.textTurn(reply: "Use pnpm?"))
        #expect(try await rig.f.manager.setUpProject(rig.project.id).agentID == chat.agent)
        #expect(await waitFor { prompts(rig).count == 1 })
        #expect(prompts(rig).first?.contains(#"\"package-lock.json\" was replaced by \"pnpm-lock.yaml\"."#) == true, "\(prompts(rig))")
        #expect(prompts(rig).first?.contains("worktrees.setup.") == true)
        #expect(ProjectSetupTests.failure(await rig.save([.setupWait: .set(.bool(false))], chat.session, chat.agent))?.code == .personRequired)
        #expect(ProjectSetupTests.failure(await record(rig, chat))?.code == .personRequired)
        _ = await waitFor { await !rig.f.agents.isInTurn(chat.agent) }
        _ = try await rig.f.manager.setUpProject(rig.project.id)
        #expect(prompts(rig).count == 1, "told already")
        // Keep Current: this change is mentioned no more, the next one is.
        await rig.answer(chat)
        #expect(ProjectSetupTests.failure(await record(rig, chat, nil, tool: nil)) == nil)
        #expect(try await checked(rig).openChange == nil)
        try GitFixture.write("b", to: "conductor.json", in: rig.f.repo)
        #expect(try await checked(rig).openChange != nil)
        // Accepted: the files as they are now are what it relies on.
        #expect(ProjectSetupTests.failure(await record(rig, chat)) == nil)
        #expect(try await setup(rig).change == nil)
        await rig.finish()
    }

    /// The same trouble after all was well is news again, and so is a review taken out of the queue unread.
    @Test func theOpenChatHearsAgainWhatItDidntReadOrWhatCameBack() async throws {
        let (rig, chat) = try await recorded(copy: [".env"])
        try rig.f.fake.enqueue(["#await", FakeLine.initialize(), "#await"])
        try await rig.f.manager.prompt(AgentPromptParams(agentID: chat.agent, text: "go on"))
        #expect(await waitFor { await rig.f.agents.isInTurn(chat.agent) })
        func queued() async throws -> [QueuedPrompt] {
            await rig.f.agents.queue(of: chat.agent, in: try #require(await rig.f.store.session(chat.session))).items
        }
        try FileManager.default.removeItem(at: rig.f.repo.appending(path: ".env"))
        _ = try await rig.f.manager.setUpProject(rig.project.id)
        _ = try await rig.f.manager.setUpProject(rig.project.id)
        let first = try await queued()
        #expect(first.count == 1, "told already")
        try await rig.f.manager.queueCancel(QueuedPromptTarget(agentID: chat.agent, id: try #require(first.first?.id)))
        _ = try await rig.f.manager.setUpProject(rig.project.id)
        #expect(try await queued().count == 1)
        try GitFixture.write("S=1", to: ".env", in: rig.f.repo)
        #expect(try await checked(rig).missing == nil)
        try FileManager.default.removeItem(at: rig.f.repo.appending(path: ".env"))
        _ = try await rig.f.manager.setUpProject(rig.project.id)
        #expect(try await queued().count == 2)
        await rig.finish()
    }

    @Test func aNewChatStartsWithWhatBroke() async throws {
        let (rig, chat) = try await recorded(copy: [".env"])
        _ = try await rig.f.manager.closeAgent(AgentCloseParams(agentID: chat.agent, force: true))
        try FileManager.default.removeItem(at: rig.f.repo.appending(path: ".env"))
        try await setCommand(rig, "npm ci")
        await rig.f.manager.checkSetup(rig.project.id, outcome: .failed(ProjectSetupFailure(command: "npm ci", session: "a", exitCode: 3)))
        let again = try await rig.start()
        #expect(again.agent != chat.agent)
        #expect(prompts(rig).first?.contains(#"\".env\", a file to copy, is no longer in the project folder."#) == true, "\(prompts(rig))")
        #expect(prompts(rig).first?.contains(#"\"npm ci\" ended with exit code 3 in a new worktree, session \"a\"."#) == true, "\(prompts(rig))")
        #expect(try await setup(rig).answered == false)
        await rig.finish()
    }

    /// An answer to what the chat asked before never accepts the review waiting behind it.
    @Test func anAnswerBeforeTheQueuedReviewDoesntOpenTheGate() async throws {
        let (rig, chat) = try await recorded()
        // A turn that never ends.
        try rig.f.fake.enqueue(["#await", FakeLine.initialize(), "#await"])
        try await rig.f.manager.prompt(AgentPromptParams(agentID: chat.agent, text: "go on"))
        #expect(await waitFor { await rig.f.agents.isInTurn(chat.agent) })
        try replaceLockfile(rig)
        _ = try await rig.f.manager.setUpProject(rig.project.id)
        let session = try #require(await rig.f.store.session(chat.session))
        #expect(await rig.f.agents.queue(of: chat.agent, in: session).items.count == 1)
        await rig.answer(chat)
        #expect(try await setup(rig).answered == false)
        await rig.finish()
    }

    // MARK: Comparison

    private typealias File = ProjectSetupRecord.File

    @Test func severalFilesInAFolderAreNotGuessedIntoReplacements() {
        let then = [File(path: "a", comparesContent: false, state: "file"), File(path: "b", comparesContent: false, state: "file"),
                    File(path: "c", comparesContent: false, state: nil), File(path: "x/d", comparesContent: false, state: nil),
                    File(path: "t", comparesContent: true, state: nil)]
        func now(_ states: [String?]) -> [File] { zip(then, states).map { var file = $0; file.state = $1; return file } }
        func kinds(_ states: [String?]) -> [String]? {
            ProjectSetupFiles.change(from: then, to: now(states))?.files.map { "\($0.path) \($0.kind.rawValue) \($0.replacement ?? "")" }
        }
        #expect(kinds(["file", "file", nil, nil, nil]) == nil)
        #expect(kinds([nil, nil, "file", nil, nil]) == ["a removed ", "b removed ", "c added "])
        #expect(kinds([nil, "file", "file", nil, nil]) == ["a replaced c"])
        // Another folder's, or another tool's, file replaces nothing.
        #expect(kinds([nil, "file", nil, "file", "h"]) == ["a removed ", "t added ", "x/d added "])
        #expect(kinds(["folder", "file", nil, nil, nil]) == ["a changed "])
        let one = ProjectSetupFiles.change(from: then, to: now(["file", "file", nil, nil, "h1"]))
        #expect(one?.id != ProjectSetupFiles.change(from: then, to: now(["file", "file", nil, nil, "h2"]))?.id)
        #expect(one?.id == ProjectSetupFiles.change(from: then, to: now(["file", "file", nil, nil, "h1"]))?.id)
    }

    @Test func contentIsReadOnlyInsideTheProjectAndOnlyWhenSmall() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let root = temp.url.appending(path: "r", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root.appending(path: "d"), withIntermediateDirectories: true)
        try Data("s".utf8).write(to: temp.url.appending(path: "out"))
        try Data(count: ProjectSetupFiles.maxContentBytes + 1).write(to: root.appending(path: "big"))
        try FileManager.default.createSymbolicLink(at: root.appending(path: "link"), withDestinationURL: temp.url.appending(path: "out"))
        func read(_ path: String) -> ProjectSetupFiles.Reading { ProjectSetupFiles.read(path, in: root, comparesContent: true) }
        #expect(read("link") == .present("file") && read("d") == .present("folder") && read("none") == .absent)
        #expect(read("big") == .present("size \(ProjectSetupFiles.maxContentBytes + 1)"))
    }

    @Test func theFoldersOnTheWayAreWatchedToo() {
        let paths = SetupWatchPaths(), id = ProjectID(host: ManagerFixture.host, local: "p")
        paths.set(id, paths: ["config/local.json"], root: URL(fileURLWithPath: "/nowhere/r"))
        #expect(paths.matches(id, eventPath: "/nowhere/r/config") && paths.matches(id, eventPath: "/nowhere/r/config/local.json"))
        #expect(!paths.matches(id, eventPath: "/nowhere/r") && !paths.matches(id, eventPath: "/nowhere/r/w/config/local.json"))
        paths.forget(id)
        #expect(!paths.matches(id, eventPath: "/nowhere/r/config"))
    }
}
