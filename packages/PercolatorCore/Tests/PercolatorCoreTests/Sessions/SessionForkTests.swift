import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct SessionForkTests {
    @Test func aRootSessionForksToANewRootSessionResumingTheCutTranscript() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let source = try await f.rootSession()
        try await f.installForkSource(source)
        let sourceBefore = try #require(await f.store.session(source.id))
        let sourceFile = f.transcriptURL(for: ManagerFixture.forkSourceID, workspace: f.repo)
        let sourceBytes = try Data(contentsOf: sourceFile)

        let created = try await f.fork(source, name: "  main fork ")
        #expect(created.promptError == nil)
        let fork = created.session
        #expect(fork.name == "main fork")
        #expect(fork.projectID == source.projectID)
        #expect(fork.workspace == .root)
        #expect(fork.status == .idle)
        let agent = try #require(fork.agents.first)
        let newID = try #require(agent.conversationID)
        #expect(newID != ManagerFixture.forkSourceID && ClaudeLaunch.isValidSessionID(newID))
        #expect(agent.previousConversationIDs.isEmpty)
        #expect(FileManager.default.fileExists(atPath: f.transcriptURL(for: newID, workspace: f.repo).path))
        #expect(await f.store.session(fork.id) == fork)

        // The source is unchanged, on disk and in state.
        #expect(await f.store.session(source.id) == sourceBefore)
        #expect(try Data(contentsOf: sourceFile) == sourceBytes)

        // History ends at the fork turn; the later prompt is not there.
        let shape = try await f.conversationShape(of: agent.id)
        #expect(shape.replies.last == ManagerFixture.middleReply)
        #expect(!shape.prompts.contains(ManagerFixture.laterPrompt))

        // The first prompt resumes the fork's own conversation.
        #expect(try await f.answeredTurn(fork) == newID)
        let launch = try #require(f.fake.launches().last)
        let resume = try #require(launch.firstIndex(of: "--resume"))
        #expect(launch[resume + 1] == newID)
        #expect(!launch.contains(ManagerFixture.forkSourceID))
    }

    @Test func theForkInheritsAccountProviderAndSettings() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let source = try await f.rootSession()
        try await f.installForkSource(source)
        let settings = AgentSettings(model: "opus", effort: "high", permissionMode: "plan")
        try await f.store.updateSession(source.id) {
            $0.accountID = Account.systemID(for: .claude)
            $0.agents[0].settings = settings
        }
        let fork = try await f.fork(source).session
        #expect(fork.accountID == Account.systemID(for: .claude))
        #expect(fork.agents[0].settings == settings)
        #expect(fork.agents[0].resolvedProvider == .claude)
    }

    @Test func forkingFromTheLastFinishedTurnKeepsItAndATurnRunningLaterStillAllowsEarlierTurns() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let source = try await f.rootSession()
        try await f.installForkSource(source)
        let last = try await f.fork(source, at: ManagerFixture.lastReply).session
        #expect(try await f.conversationShape(of: last.agents[0].id).replies.last == ManagerFixture.lastReply)

        // A later turn is running (the agent's live conversation): earlier turns fork, the open one doesn't.
        try await f.store.updateSession(source.id) { $0.agents[0].turn = .running }
        let running = try #require(await f.store.session(source.id))
        let middle = try await f.fork(running, at: ManagerFixture.middleReply).session
        #expect(try await f.conversationShape(of: middle.agents[0].id).replies.last == ManagerFixture.middleReply)
        #expect(await forkErrorCode { try await f.fork(running, at: ManagerFixture.lastReply) } == .forkPointNotFound)
    }

    /// A quiet turn a background task woke the agent for (#484) sets no `Agent.turn`; its transcript is still open.
    @Test func aQuietWokenTurnKeepsTheLastTurnOpen() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let source = try await f.rootSession()
        try await f.installForkSource(source)
        let agent = source.agents[0].id
        try f.fake.enqueue([
            "#await", FakeLine.initialize(), FakeLine.result("ok"),
            FakeLine.initialize(), FakeLine.text("tick", messageID: "msg_tick"), "#waitfile go", FakeLine.wokenResult("tick"),
        ])
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "watch"))
        _ = await events.statuses(of: source.id, from: .idle, until: .idle)
        #expect(await TerminalProbe.eventually { await f.agents.conversation(of: agent).items.contains { item in
            if case let .assistant(message) = item { message.id == "msg_tick" } else { false }
        } })
        let current = try #require(await f.store.session(source.id))
        #expect(current.agents[0].turn == nil)
        #expect(await forkErrorCode { try await f.fork(current, at: ManagerFixture.lastReply) } == .forkPointNotFound)
        try f.fake.touch("go")
        await f.agents.stop([agent])
    }

    @Test func aReplyFromBeforeAClearIsFoundInAPreviousConversation() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let source = try await f.rootSession()
        try await f.installForkSource(source)
        let current = "00000000-0000-4000-8000-0000000000f2"
        try await f.installForkSource(source, conversationID: current, data: ConversationBoundsTests.transcript(turns: 1, answerLength: 4))
        try await f.store.updateSession(source.id) { $0.agents[0].previousConversationIDs = [ManagerFixture.forkSourceID] }
        let latest = try #require(await f.store.session(source.id))
        let fork = try await f.fork(latest, at: ManagerFixture.middleReply).session
        #expect(try await f.conversationShape(of: fork.agents[0].id).replies.last == ManagerFixture.middleReply)
    }

    /// The turn results (`TurnLog`, not in Claude's transcript) of the source's kept turns come with the fork, so its
    /// rebuilt history has the same footers as the source's up to the cut.
    @Test func theForkKeepsTheSourcesTurnResultsUpToTheCut() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let source = try await f.rootSession()
        try await f.installForkSource(source)
        let log = TurnLog(directory: f.paths.projectDirectory(source.projectID).appending(path: "turns", directoryHint: .isDirectory))
        // The fixture's three turns end at 20:12:08.08 (interrupted), 20:12:11.15 and 20:12:17.56.
        for (stamp, duration) in [("2026-10-16T20:12:08.090Z", 1), ("2026-10-16T20:12:11.500Z", 2), ("2026-10-16T20:12:18.000Z", 3)] {
            let at = try #require(ClaudeAdapter.timestamp(stamp))
            try log.append(
                TurnResult(isError: false, subtype: "success", text: nil, durationMs: duration, costUSD: 0.5), at: at,
                cacheTTL: duration == 1 ? 3600 : nil, for: source.agents[0].id
            )
        }
        func results(_ agent: AgentID) async throws -> [Int?] {
            let (snapshot, _) = try await f.agents.subscribe(agent)
            return snapshot.conversation.items.compactMap { if case .turnResult(let result) = $0 { result.durationMs } else { nil } }
        }
        #expect(try await results(source.agents[0].id) == [1, 2, 3])

        // Idle compactions (#449) before the cut come too; their cache TTLs with the results.
        let compaction = TurnLog.IdleCompaction(notice: AgentNotice(id: "b1", level: .info, text: "Compacted while idle"), prompt: "/compact")
        try log.append(compaction, at: try #require(ClaudeAdapter.timestamp("2026-10-16T20:12:09.000Z")), for: source.agents[0].id)
        try log.append(compaction, at: try #require(ClaudeAdapter.timestamp("2026-10-16T20:12:19.000Z")), for: source.agents[0].id)

        let middle = try await f.fork(source).session
        #expect(try await results(middle.agents[0].id) == [1, 2])
        #expect(log.readIdleCompactions(middle.agents[0].id).count == 1)
        #expect(log.read(middle.agents[0].id).map(\.cacheTTL) == [3600, nil])
        let last = try await f.fork(source, at: ManagerFixture.lastReply, name: "last").session
        #expect(try await results(last.agents[0].id) == [1, 2, 3])
        #expect(log.readIdleCompactions(last.agents[0].id).count == 2)
    }

    @Test func refusals() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let source = try await f.rootSession()
        let before = await f.nonHomeSessions().count
        // No conversation yet.
        #expect(await forkErrorCode { try await f.fork(source) } == .forkPointNotFound)
        try await f.installForkSource(source)
        #expect(await forkErrorCode { try await f.fork(source, at: "msg_unknown") } == .forkPointNotFound)
        #expect(await forkErrorCode { try await f.fork(source, name: "   ") } == .invalidRequest)
        let ghost = SessionForkParams(
            sessionID: SessionID(host: ManagerFixture.host), agentID: source.agents[0].id, messageID: ManagerFixture.middleReply,
            workspace: .same, name: "x"
        )
        #expect(await forkErrorCode { try await f.manager.forkSession(ghost) } == .notFound)
        var otherAgent = ghost
        otherAgent.sessionID = source.id
        otherAgent.agentID = AgentID(host: ManagerFixture.host)
        #expect(await forkErrorCode { try await f.manager.forkSession(otherAgent) } == .notFound)
        // A provider that can't fork (an unregistered one reads as `ProviderInfo.unknown`, fork false).
        try await f.store.updateSession(source.id) { $0.agents[0].provider = Agent.unreadableProvider }
        #expect(await forkErrorCode { try await f.fork(source) } == .providerUnavailable)
        // Nothing was created by any refusal.
        #expect(await f.nonHomeSessions().count == before)
    }

    @Test func aProviderThatReportsForkButDoesNotImplementItIsRefused() async throws {
        let providerID: ProviderID = "alias"
        var alias = AliasProvider(providerID)
        alias.fork = true
        let f = try await ManagerFixture.make(providers: AgentProviders([ClaudeProvider(), alias]))
        defer { f.temp.remove() }
        let source = try await f.rootSession()
        try await f.installForkSource(source)
        try await f.store.updateSession(source.id) { $0.agents[0].provider = providerID }
        let before = await f.nonHomeSessions().count
        #expect(await forkErrorCode { try await f.fork(source) } == .providerUnavailable)
        #expect(await f.nonHomeSessions().count == before)
    }

    @Test func anAgentInATerminalCantBeForked() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let source = try await f.rootSession()
        try await f.installForkSource(source)
        try await f.store.updateSession(source.id) { $0.agents[0].mode = .terminal }
        let before = await f.nonHomeSessions().count
        #expect(await forkErrorCode { try await f.fork(source) } == .inTerminal)
        #expect(await f.nonHomeSessions().count == before)
        try await f.store.updateSession(source.id) { $0.agents[0].mode = .rendered }
        _ = try await f.fork(source)
    }

    @Test func aSourceArchivedMidForkIsRefusedAndTheWrittenTranscriptRemoved() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let source = try await f.rootSession()
        try await f.installForkSource(source)
        let folder = f.transcriptURL(for: ManagerFixture.forkSourceID, workspace: f.repo).deletingLastPathComponent()
        let filesBefore = try FileManager.default.contentsOfDirectory(atPath: folder.path).count
        let before = await f.nonHomeSessions().count
        let manager = f.manager, sessionID = source.id
        await manager.setBeforeForkInsertForTesting {
            _ = try? await manager.archiveSession(SessionArchiveParams(sessionID: sessionID, removeWorktree: false, force: true))
        }
        #expect(await forkErrorCode { try await f.fork(source) } == .invalidRequest)
        #expect(await f.nonHomeSessions().count == before)
        // The transcript the fork wrote is gone again; the source's own stays.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == filesBefore)
    }

    @Test func aMissingSourceFailsTheRecheckWithNotFound() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let source = try await f.rootSession()
        let ghost = SessionID(host: ManagerFixture.host)
        #expect(await forkErrorCode { try await f.manager.recheckForkSource(ghost, agentID: source.agents[0].id) } == .notFound)
        #expect(await forkErrorCode { try await f.manager.recheckForkSource(source.id, agentID: AgentID(host: ManagerFixture.host)) } == .notFound)
    }

    @Test func anArchivedSourceIsRefused() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let source = try await f.rootSession()
        try await f.installForkSource(source)
        _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: source.id, removeWorktree: false, force: true))
        #expect(await forkErrorCode { try await f.fork(source) } == .invalidRequest)
    }

    @Test func theForkSurvivesARestartAndResumes() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let source = try await f.rootSession()
        try await f.installForkSource(source)
        let fork = try await f.fork(source).session
        let newID = try #require(fork.agents[0].conversationID)

        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        _ = try await reloaded.load()
        let restored = try #require(await reloaded.session(fork.id))
        #expect(restored.agents[0].conversationID == newID)
        #expect(restored.workspace == fork.workspace)
        #expect(restored.accountID == fork.accountID)

        // A fresh launch (as after a restart) resumes it: the id is stored and its transcript exists.
        await f.agents.stop([fork.agents[0].id])
        #expect(try await f.answeredTurn(fork) == newID)
        #expect(f.fake.launches().last?.contains("--resume") == true)
    }

    @Test func archivingEitherSessionLeavesTheOthersTranscript() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let source = try await f.rootSession()
        try await f.installForkSource(source)
        let fork = try await f.fork(source).session
        let newID = try #require(fork.agents[0].conversationID)
        _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: fork.id, removeWorktree: true, force: true))
        #expect(FileManager.default.fileExists(atPath: f.transcriptURL(for: ManagerFixture.forkSourceID, workspace: f.repo).path))
        _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: source.id, removeWorktree: true, force: true))
        #expect(FileManager.default.fileExists(atPath: f.transcriptURL(for: newID, workspace: f.repo).path))
    }

    @Test func theRequestHandlerAnswersWithSessionCreated() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let source = try await f.rootSession()
        try await f.installForkSource(source)
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        let params = SessionForkParams(
            sessionID: source.id, agentID: source.agents[0].id, messageID: ManagerFixture.middleReply, workspace: .same, name: "via handler"
        )
        guard case let .sessionCreated(created) = await handler.handle(.sessionFork(params)) else {
            Issue.record("expected sessionCreated"); return
        }
        #expect(created.session.name == "via handler")
        var bad = params
        bad.messageID = "msg_unknown"
        guard case let .failure(error) = await handler.handle(.sessionFork(bad)) else { Issue.record("expected failure"); return }
        #expect(error.code == .forkPointNotFound)
    }
}
