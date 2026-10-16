import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite struct AgentSupervisorTests {
    @Test(.timeLimit(.minutes(1)))
    func aPromptRunsATurnAndTheSessionFollowsIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(FakeLine.textTurn(reply: "Hi"))
        var events = f.hub.subscribe().makeAsyncIterator()

        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "hello"))
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])

        let stored = try #require(await f.store.session(session.id))
        let claudeID = try #require(stored.agents[0].claudeSessionID)
        #expect(stored.agents[0].previousClaudeSessionIDs.isEmpty)
        #expect(stored.agents[0].lastExit == nil)
        #expect(f.fake.launches().first?.suffix(2) == ["--session-id", claudeID])
        #expect(f.fake.stdinLines() == [#"{"message":{"content":"hello","role":"user"},"type":"user"}"#])
        #expect(await f.agents.conversation(of: agent).items.count == 3)
        await f.agents.stop([agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func permissionRequestsMoveTheSessionThroughWaiting() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue([
            "#await",
            FakeLine.initialize(),
            FakeLine.toolUse(id: "t1", command: "ls"),
            FakeLine.permission(requestID: "r1", toolUseID: "t1", command: "ls"),
            "#await",
            FakeLine.toolResult(toolUseID: "t1", content: "a.txt"),
            FakeLine.text("Listed", messageID: "msg_2"),
            FakeLine.result("Listed"),
        ])
        var events = f.hub.subscribe().makeAsyncIterator()

        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "list"))
        #expect(await events.statuses(of: session.id, from: .idle, until: .waiting) == [.running, .waiting])
        try await f.agents.respond(to: "r1", from: agent, with: .allow)
        #expect(await events.statuses(of: session.id, from: .waiting, until: .idle) == [.running, .idle])
        await f.agents.stop([agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func aCrashStopsTheSessionWithTheReason() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(["#await", FakeLine.initialize(), "#stderr boom", "#exit 2"])
        var events = f.hub.subscribe().makeAsyncIterator()

        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "go"))
        #expect(await events.statuses(of: session.id, from: .idle, until: .stopped) == [.running, .stopped])
        let exit = try #require(await f.store.session(session.id)?.agents[0].lastExit)
        #expect(exit == AgentExit(reason: .crashed, message: "Claude exited with status 2: boom", at: ManagerFixture.now))
    }

    @Test(.timeLimit(.minutes(1)))
    func aLaunchFailureStopsTheSessionAndThrows() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try ManagerFixture.writeConfig(paths: f.paths, fake: f.fake, claudeHome: f.claudeHome, binaryPath: "/nonexistent/claude")
        let session = try await f.rootSession()
        let error = await #expect(throws: ProtocolError.self) {
            try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "go"))
        }
        #expect(error?.code == .launchFailed)
        let stored = try #require(await f.store.session(session.id))
        #expect(stored.status == .stopped)
        #expect(stored.agents[0].lastExit?.reason == .launchFailed)
    }

    @Test(.timeLimit(.minutes(1)))
    func theNextLaunchResumesOnceClaudeHasATranscript() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(FakeLine.textTurn(reply: "one"))
        try f.fake.enqueue(FakeLine.textTurn(reply: "two"))
        var events = f.hub.subscribe().makeAsyncIterator()

        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "first"))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)
        let claudeID = try #require(await f.store.session(session.id)?.agents[0].claudeSessionID)
        // Real Claude writes this; the fake doesn't.
        let transcript = f.transcriptURL(for: claudeID)
        try FileManager.default.createDirectory(at: transcript.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: transcript)
        await f.agents.stop([agent])

        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "second"))
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        #expect(f.fake.launches().count == 2)
        #expect(f.fake.launches().last?.suffix(2) == ["--resume", claudeID])
        await f.agents.stop([agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func aNewClaudeSessionIDIsRecordedWithItsPredecessor() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(FakeLine.textTurn(sessionID: "forked", reply: "ok"))
        var events = f.hub.subscribe().makeAsyncIterator()

        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "go"))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)
        let original = try #require(f.fake.launches().first?.last)
        let stored = try #require(await f.store.session(session.id))
        #expect(stored.agents[0].claudeSessionID == "forked")
        #expect(stored.agents[0].previousClaudeSessionIDs == [original])
        await f.agents.stop([agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func aPromptMidTurnIsBusyAndArchiveStopsTheAgent() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(["#await", FakeLine.initialize(), "#hang"])
        var events = f.hub.subscribe().makeAsyncIterator()

        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "long"))
        _ = await events.statuses(of: session.id, from: .idle, until: .running)
        let busy = await #expect(throws: ProtocolError.self) {
            try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "again"))
        }
        #expect(busy?.code == .sessionBusy)

        let archived = try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))
        #expect(archived.status == .archived)
        #expect(await !f.agents.isProcessRunning(agent))
    }

    @Test(.timeLimit(.minutes(1)))
    func invalidPromptsAreRejected() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id

        let empty = await #expect(throws: ProtocolError.self) { try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "  \n")) }
        #expect(empty?.code == .invalidRequest)
        let unknown = await #expect(throws: ProtocolError.self) {
            try await f.manager.prompt(AgentPromptParams(agentID: AgentID(host: ManagerFixture.host, local: "nope"), text: "hi"))
        }
        #expect(unknown?.code == .notFound)
        _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))
        let archived = await #expect(throws: ProtocolError.self) { try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "hi")) }
        #expect(archived?.code == .invalidRequest)
        #expect(f.fake.launches().isEmpty)
    }
}
