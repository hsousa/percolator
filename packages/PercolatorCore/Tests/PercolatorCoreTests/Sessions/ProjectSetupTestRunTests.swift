import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `project.testSetup` (#1383): the setup in a throwaway worktree, which is gone whatever happened.
@Suite(.timeLimit(.minutes(1))) struct ProjectSetupTestRunTests {
    private typealias Rig = ProjectSetupTests.Rig
    private typealias Chat = (session: SessionID, agent: AgentID)

    /// An answered setup chat of a project whose setup is `command` and `copy`, trusted.
    private func rig(_ command: String?, copy: [String] = [], trusted: Bool = true) async throws -> (Rig, Chat) {
        let rig = try await Rig.make(loginShell: URL(fileURLWithPath: "/bin/zsh"))
        try GitFixture.write("SECRET=1", to: ".env", in: rig.f.repo)
        let chat = try await rig.start()
        await rig.answer(chat)
        var changes: [ProjectSettingKey: SettingChange] = [:]
        if let command { changes[.setupCommand] = .set(.string(command)) }
        if !copy.isEmpty { changes[.setupCopy] = .set(.strings(copy)) }
        if !changes.isEmpty { #expect(ProjectSetupTests.failure(await rig.save(changes, chat.session, chat.agent)) == nil) }
        if command != nil, trusted {
            try rig.f.fake.enqueue(FakeLine.textTurn(reply: "Test it?"))
            try await rig.trust()
        }
        return (rig, chat)
    }

    private func run(_ rig: Rig, _ chat: Chat) async -> Response {
        await rig.tool(.projectTestSetup(SessionTarget(sessionID: chat.session)), chat.session, chat.agent)
    }

    private func test(_ response: Response) -> ProjectSetupTest? {
        if case .projectSetupTest(let test) = response { return test }
        return nil
    }

    private func leftovers(_ rig: Rig) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: rig.f.paths.setupTestsRoot.path)) ?? []
    }

    /// The folder and git's record of it.
    private func isGone(_ rig: Rig) async -> Bool {
        let listed = (try? await GitFixture.git(["worktree", "list"], in: rig.f.repo)) ?? "setup-tests"
        return leftovers(rig).isEmpty && !listed.contains("setup-tests")
    }

    @Test func aWorkingSetupPassesAndLeavesNothing() async throws {
        let (rig, chat) = try await rig("cat .env; pwd", copy: [".env"])
        let result = try #require(test(await run(rig, chat)))
        #expect(result.passed && result.exitCode == 0 && result.copied == [".env"] && result.problems.isEmpty)
        #expect(result.output.contains("SECRET=1") && result.output.contains("/setup-tests/"), "\(result.output)")
        #expect(await waitFor { await isGone(rig) })
        #expect(await rig.f.store.sessions(in: rig.project.id).map(\.id) == [chat.session], "never a session")
        await rig.finish()
    }

    @Test func aFailingCommandAndACopyThatMatchesNothingAreReported() async throws {
        let (rig, chat) = try await rig("echo broken >&2; exit 3", copy: [".env", "missing.env"])
        let result = try #require(test(await run(rig, chat)))
        #expect(!result.passed && result.exitCode == 3 && result.copied == [".env"])
        #expect(result.problems.count == 1 && result.problems.first?.contains("missing.env") == true, "\(result.problems)")
        #expect(result.output.contains("broken"))
        #expect(await waitFor { await isGone(rig) })
        await rig.finish()
    }

    @Test func aCommandThatNeverEndsIsStopped() async throws {
        let (rig, chat) = try await rig("sleep 50")
        await rig.f.manager.setSetupTestTimeout(.milliseconds(300))
        let result = try #require(test(await run(rig, chat)))
        #expect(result.timedOut && !result.passed && result.exitCode == nil)
        #expect(await waitFor { await isGone(rig) })
        await rig.finish()
    }

    /// Whatever the repository's text made the agent do: a command the person hasn't trusted never runs.
    @Test func anUntrustedCommandNeverRuns() async throws {
        let (rig, chat) = try await rig("touch ../ran", trusted: false)
        #expect(ProjectSetupTests.failure(await run(rig, chat))?.code == .personRequired)
        #expect(leftovers(rig).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: rig.f.paths.setupTestsRoot.appending(path: "ran").path))
        await rig.finish()
    }

    @Test func onlyTheSetupChatTestsAndOnlyASetupThatExists() async throws {
        let (rig, chat) = try await rig(nil)
        #expect(ProjectSetupTests.failure(await run(rig, chat))?.code == .invalidRequest)
        let other = try await rig.f.rootSession(in: rig.project.id, named: "other")
        let agent = other.agents[0].id
        #expect(ProjectSetupTests.failure(await run(rig, (other.id, agent)))?.code == .permissionDenied)
        #expect(ProjectSetupTests.failure(await rig.tool(.projectTestSetup(SessionTarget(sessionID: chat.session)), other.id, agent)) != nil)
        #expect(ProjectSetupTests.failure(await rig.person(.projectTestSetup(SessionTarget(sessionID: chat.session))))?.code == .invalidRequest)
        await rig.finish()
    }

    @Test func removingTheProjectStopsTheTestAndItsWorktreeGoes() async throws {
        let (rig, chat) = try await rig("sleep 50")
        async let running = run(rig, chat)
        #expect(await waitFor { !leftovers(rig).isEmpty })
        // Refused, and the test goes on.
        let refused = await #expect(throws: ProtocolError.self) {
            try await rig.f.manager.removeProject(rig.project.id, removeWorktrees: true, force: false)
        }
        #expect(refused?.code == .sessionBusy && !leftovers(rig).isEmpty)
        #expect(await rig.f.manager.setupTests[rig.project.id]?.task.isCancelled == false)
        _ = try await rig.f.manager.removeProject(rig.project.id, removeWorktrees: true, force: true)
        #expect(ProjectSetupTests.failure(await running) != nil)
        #expect(await waitFor { await isGone(rig) })
        await rig.finish()
    }

    @Test func stoppingTheDaemonStopsTheTestAndNoneStartsAfter() async throws {
        let (rig, chat) = try await rig("sleep 50")
        async let running = run(rig, chat)
        #expect(await waitFor { !leftovers(rig).isEmpty })
        await rig.f.manager.beginShutdown()
        #expect(ProjectSetupTests.failure(await running) != nil)
        #expect(await waitFor { leftovers(rig).isEmpty })
        #expect(ProjectSetupTests.failure(await run(rig, chat))?.code == .invalidRequest)
        await rig.finish()
    }

    /// A trusted command underneath doesn't hide the one that waits.
    @Test func aTrustedLayerBelowDoesNotStandInForTheCommandThatWaits() async throws {
        let (rig, chat) = try await rig("true")
        try GitFixture.write(#"{"worktrees": {"setup": {"command": "echo changed"}}}"#, to: ".percolator.json", in: rig.f.repo)
        await rig.f.manager.configFilesChanged(rig.project.id)
        _ = try await rig.f.manager.updateProjectSetting(
            UpdateProjectSettingParams(projectID: rig.project.id, key: .setupCommand, user: .remove))
        try await rig.trust()
        try GitFixture.write(#"{"worktrees": {"setup": {"command": "echo mine"}}}"#, to: ".percolator.local.json", in: rig.f.repo)
        await rig.f.manager.configFilesChanged(rig.project.id)
        #expect(ProjectSetupTests.failure(await run(rig, chat))?.code == .personRequired)
        await rig.finish()
    }

    @Test(arguments: [true, false]) func stoppingOrClosingTheChatStopsItsTest(closing: Bool) async throws {
        let (rig, chat) = try await rig("sleep 50")
        async let running = run(rig, chat)
        #expect(await waitFor { !leftovers(rig).isEmpty })
        if closing {
            _ = try await rig.f.manager.closeAgent(AgentCloseParams(agentID: chat.agent, force: true))
        } else {
            _ = await rig.person(.agentInterrupt(AgentTarget(agentID: chat.agent)))
        }
        #expect(ProjectSetupTests.failure(await running)?.message == "The test was stopped")
        #expect(await waitFor { await isGone(rig) })
        await rig.finish()
    }

    @Test func aTestOfAChangedSetupReplacesTheOneThatRuns() async throws {
        let (rig, chat) = try await rig("sleep 50")
        async let old = run(rig, chat)
        #expect(await waitFor { !leftovers(rig).isEmpty })
        #expect(ProjectSetupTests.failure(await rig.save([.setupCommand: .set(.string("echo fixed"))], chat.session, chat.agent)) == nil)
        try rig.f.fake.enqueue(FakeLine.textTurn(reply: "Again?"))
        try await rig.trust()
        #expect(test(await run(rig, chat))?.output.contains("fixed") == true)
        #expect(ProjectSetupTests.failure(await old) != nil)
        await rig.finish()
    }

    /// A teardown that outlasts the shutdown never holds it up.
    @Test func stoppingTheDaemonStopsATeardownToo() async throws {
        let (rig, chat) = try await rig("true")
        // The person's own change: it keeps the file trusted.
        _ = try await rig.f.manager.updateProjectSetting(
            UpdateProjectSettingParams(projectID: rig.project.id, key: .teardownCommand, user: .set(.string("sleep 50"))))
        async let running = run(rig, chat)
        #expect(await waitFor { await rig.f.manager.setupTests[rig.project.id]?.teardown != nil })
        await rig.f.manager.beginShutdown()
        _ = await running
        #expect(await waitFor { leftovers(rig).isEmpty })
        await rig.finish()
    }

    @Test func anAgentThatOnlyReadsRunsNothing() async throws {
        let (rig, chat) = try await rig("true")
        try await rig.f.store.updateSession(chat.session) { session in
            let index = session.agents.firstIndex { $0.id == chat.agent }!
            session.agents[index].settings = AgentSettings(permissionMode: "plan")
        }
        #expect(ProjectSetupTests.failure(await run(rig, chat))?.message == RequestHandler.readOnlyAgentTest)
        #expect(leftovers(rig).isEmpty)
        await rig.finish()
    }

    /// A session there would lose its work when the test ends.
    @Test func noSessionOpensInATestsWorktree() async throws {
        let (rig, _) = try await rig(nil)
        let path = rig.f.paths.setupTestsRoot.appending(path: "running", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: rig.f.paths.setupTestsRoot, withIntermediateDirectories: true)
        try await GitFixture.git(["worktree", "add", "--detach", path.path], in: rig.f.repo)
        let error = await #expect(throws: ProtocolError.self) {
            try await rig.f.manager.createSession(
                SessionCreateParams(projectID: rig.project.id, name: "x", workspace: .existingWorktree(path: path.path)))
        }
        #expect(error?.code == .invalidRequest && error?.message.contains("setup test") == true, "\(String(describing: error))")
        await rig.finish()
    }

    @Test func aCheckoutGitCannotMakeIsAnError() async throws {
        let (rig, chat) = try await rig("true")
        try await GitFixture.git(["update-ref", "-d", "HEAD"], in: rig.f.repo)
        #expect(ProjectSetupTests.failure(await run(rig, chat))?.code == .gitFailed)
        #expect(leftovers(rig).isEmpty)
        await rig.finish()
    }

    /// A daemon that died during a test.
    @Test func startupRemovesAnUnfinishedTestsWorktree() async throws {
        let (rig, _) = try await rig(nil)
        let left = rig.f.paths.setupTestsRoot.appending(path: "left", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: rig.f.paths.setupTestsRoot, withIntermediateDirectories: true)
        try await GitFixture.git(["worktree", "add", "--detach", left.path], in: rig.f.repo)
        await rig.f.manager.startWorktreeTrashSweep()
        #expect(leftovers(rig).isEmpty)
        #expect(await waitFor { await isGone(rig) })
        await rig.finish()
    }
}
