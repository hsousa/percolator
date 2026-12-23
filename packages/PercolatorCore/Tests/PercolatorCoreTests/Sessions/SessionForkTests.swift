import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct SessionForkTests {
    @Test func aRootSessionForksToANewRootSessionResumingTheCutTranscript() async throws {
        let f = try await ManagerFixture.make(recordConversations: true)
        defer { f.temp.remove() }
        let source = try await f.rootSession()
        try await f.installForkSource(source)
        f.recordForkSourceRows(source)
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

    @Test func theForkInheritsAccountProviderSettingsAndXcode() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let source = try await f.rootSession()
        try await f.installForkSource(source)
        let settings = AgentSettings(model: "opus", effort: "high", permissionMode: "plan")
        try await f.store.updateSession(source.id) {
            $0.agents[0].accountID = Account.systemID(for: .claude)
            $0.agents[0].settings = settings
            $0.xcode = "27.3 beta 2"
        }
        let fork = try await f.fork(source).session
        #expect(fork.agents[0].accountID == Account.systemID(for: .claude))
        #expect(fork.xcode == "27.3 beta 2")
        #expect(fork.agents[0].settings == settings)
        #expect(fork.agents[0].resolvedProvider == .claude)
    }

    @Test func forkingFromTheLastFinishedTurnKeepsItAndATurnRunningLaterStillAllowsEarlierTurns() async throws {
        let f = try await ManagerFixture.make(recordConversations: true)
        defer { f.temp.remove() }
        let source = try await f.rootSession()
        try await f.installForkSource(source)
        f.recordForkSourceRows(source)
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
        let f = try await ManagerFixture.make(recordConversations: true)
        defer { f.temp.remove() }
        let source = try await f.rootSession()
        try await f.installForkSource(source)
        f.recordForkSourceRows(source, then: [.conversationCleared, ConversationLogTests.prompt("after the clear"), ConversationLogTests.turnEnd()])
        let current = "00000000-0000-4000-8000-0000000000f2"
        try await f.installForkSource(source, conversationID: current, data: ConversationBoundsTests.transcript(turns: 1, answerLength: 4))
        try await f.store.updateSession(source.id) { $0.agents[0].previousConversationIDs = [ManagerFixture.forkSourceID] }
        let latest = try #require(await f.store.session(source.id))
        let fork = try await f.fork(latest, at: ManagerFixture.middleReply).session
        #expect(try await f.conversationShape(of: fork.agents[0].id).replies.last == ManagerFixture.middleReply)
    }

    @Test func refusals() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let source = try await f.rootSession()
        let before = await f.allSessions().count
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
        // #869: the provider deleted its copy of the conversation (history still reads from the store).
        let transcript = f.transcriptURL(for: ManagerFixture.forkSourceID, workspace: try await f.workspaceURL(of: source))
        let saved = try Data(contentsOf: transcript)
        try FileManager.default.removeItem(at: transcript)
        #expect(await forkErrorCode { try await f.fork(source) } == .conversationUnavailable)
        try saved.write(to: transcript)
        // Kept but unreadable reads the same.
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: transcript.path)
        #expect(await forkErrorCode { try await f.fork(source) } == .conversationUnavailable)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: transcript.path)
        // A provider that can't fork (an unregistered one reads as `ProviderInfo.unknown`, fork false).
        try await f.store.updateSession(source.id) { $0.agents[0].provider = Agent.unreadableProvider }
        #expect(await forkErrorCode { try await f.fork(source) } == .providerUnavailable)
        // Nothing was created by any refusal.
        #expect(await f.allSessions().count == before)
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
        let before = await f.allSessions().count
        #expect(await forkErrorCode { try await f.fork(source) } == .providerUnavailable)
        #expect(await f.allSessions().count == before)
    }

    @Test func aSourceArchivedMidForkIsRefusedAndTheWrittenTranscriptRemoved() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let source = try await f.rootSession()
        try await f.installForkSource(source)
        let folder = f.transcriptURL(for: ManagerFixture.forkSourceID, workspace: f.repo).deletingLastPathComponent()
        let filesBefore = try FileManager.default.contentsOfDirectory(atPath: folder.path).count
        let before = await f.allSessions().count
        let manager = f.manager, sessionID = source.id
        await manager.setBeforeForkInsertForTesting {
            _ = try? await manager.archiveSession(SessionArchiveParams(sessionID: sessionID, removeWorktree: false, force: true))
        }
        #expect(await forkErrorCode { try await f.fork(source) } == .invalidRequest)
        #expect(await f.allSessions().count == before)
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
        #expect(restored.agents[0].accountID == fork.agents[0].accountID)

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
