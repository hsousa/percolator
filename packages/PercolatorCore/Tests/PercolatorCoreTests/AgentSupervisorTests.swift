import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct AgentSupervisorTests {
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
        let claudeID = try #require(stored.agents[0].conversationID)
        #expect(stored.agents[0].previousConversationIDs.isEmpty)
        #expect(stored.agents[0].lastExit == nil)
        #expect(f.fake.launches().first?.suffix(2) == ["--session-id", claudeID])
        #expect(f.fake.userLines() == [#"{"message":{"content":"hello","role":"user"},"type":"user"}"#])
        #expect(await f.agents.conversation(of: agent).items.count == 3)
        await f.agents.stop([agent])
    }

    /// A second agent in `session`, as sessions will have once they hold several.
    private func addSecondAgent(to session: Session, in f: ManagerFixture) async throws -> AgentID {
        let second = AgentID(host: ManagerFixture.host, local: "second")
        try await f.store.updateSession(session.id) {
            $0.agents.append(Agent(id: second, conversationID: nil, previousConversationIDs: []))
        }
        return second
    }

    @Test(.timeLimit(.minutes(1)))
    func oneAgentEndingItsTurnDoesNotHideAnotherRunning() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let first = session.agents[0].id
        let second = try await addSecondAgent(to: session, in: f)
        try f.fake.enqueue(["#await", FakeLine.initialize(), "#hang"])
        try f.fake.enqueue(FakeLine.textTurn(reply: "Hi"))
        var events = f.hub.subscribe().makeAsyncIterator()

        try await f.manager.prompt(AgentPromptParams(agentID: first, text: "long"))
        _ = await events.statuses(of: session.id, from: .idle, until: .running)
        // Launches race for the queue: the second starts only once the first has taken its scenario.
        let taken = f.fake.directory.appending(path: "001.scenario.used")
        #expect(await TerminalProbe.eventually { FileManager.default.fileExists(atPath: taken.path) })
        try await f.manager.prompt(AgentPromptParams(agentID: second, text: "short"))
        // The second agent's turn ran and ended (its stored turn went running → nil); the first is still going.
        #expect(await waitFor {
            let agents = await f.store.session(session.id)?.agents
            let replied = await f.agents.conversation(of: second).items.count == 3
            return replied && agents?[1].turn == nil && f.fake.launches().count == 2
        })
        let stored = try #require(await f.store.session(session.id))
        #expect(stored.agents[0].turn == .running)
        #expect(stored.agents[1].turn == nil)
        #expect(stored.status == .running)
        await f.agents.stop([first, second])
    }

    @Test func aSessionIsWaitingWhileAnyAgentWaitsAndStoppedOnlyWhenNothingElseRuns() {
        func agent(_ turn: AgentTurnState?, exit: Bool = false) -> Agent {
            Agent(
                id: AgentID(host: ManagerFixture.host, local: UUID().uuidString), conversationID: nil, previousConversationIDs: [],
                lastExit: exit ? AgentExit(reason: .crashed, message: "x", at: ManagerFixture.now) : nil, turn: turn
            )
        }
        #expect(AgentSupervisor.status(of: []) == .idle)
        #expect(AgentSupervisor.status(of: [agent(nil), agent(nil)]) == .idle)
        #expect(AgentSupervisor.status(of: [agent(.running), agent(nil)]) == .running)
        #expect(AgentSupervisor.status(of: [agent(.running), agent(.waiting)]) == .waiting)
        #expect(AgentSupervisor.status(of: [agent(nil, exit: true), agent(.running)]) == .running)
        #expect(AgentSupervisor.status(of: [agent(nil, exit: true), agent(nil)]) == .stopped)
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
        let session = try await f.rootSession()
        // After the create (which refuses a provider that can't run): the binary went away since.
        try ManagerFixture.writeConfig(paths: f.paths, fake: f.fake, claudeHome: f.claudeHome, binaryPath: "/nonexistent/claude")
        let error = await #expect(throws: ProtocolError.self) {
            try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "go"))
        }
        #expect(error?.code == .launchFailed)
        let stored = try #require(await f.store.session(session.id))
        #expect(stored.status == .stopped)
        #expect(stored.agents[0].lastExit?.reason == .launchFailed)
    }

    @Test(.timeLimit(.minutes(1)))
    func aCrashDuringLaunchIsNeverOverwrittenWithALaunchFailure() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        // Exits at once, racing the start. Before the prompt is published (the runner suspends in the handshake right
        // after the spawn, so a loaded machine sees the exit there: #710) the launch failed and the prompt
        // throws "Couldn't start"; during the flush before the write, or at the write, it is a crash and the prompt throws
        // another launch failure, which must never overwrite it; after the write it is a crash and the prompt returns.
        try f.fake.enqueue(["#exit 1"])
        var thrown: ProtocolError?
        do { try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "go")) } catch let error as ProtocolError { thrown = error }
        let expected: AgentExit.Reason = thrown?.message.hasPrefix("Couldn't start") == true ? .launchFailed : .crashed
        #expect(thrown == nil || thrown?.code == .launchFailed)
        #expect(await waitFor { await f.store.session(session.id)?.agents[0].lastExit?.reason == expected }, "prompt threw \(String(describing: thrown))")
        let stored = try #require(await f.store.session(session.id))
        #expect(stored.agents[0].lastExit?.reason == expected)
        #expect(stored.status == .stopped)
        await f.agents.stop([agent])
        #expect(await f.store.session(session.id)?.agents[0].lastExit?.reason == expected)
    }

    @Test(.timeLimit(.minutes(1)))
    func aStoredSessionIDThatIsNotAUUIDIsReplacedBeforeLaunch() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try await f.store.updateSession(session.id) { $0.agents[0].conversationID = "--evil" }
        try f.fake.enqueue(FakeLine.textTurn(reply: "ok"))
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "hi"))
        // The prompt returns once written; the fake logs its arguments as it starts.
        #expect(await waitFor { !f.fake.launches().isEmpty })
        let stored = try #require(await f.store.session(session.id)?.agents[0].conversationID)
        #expect(ClaudeLaunch.isValidSessionID(stored))
        let launch = try #require(f.fake.launches().first)
        #expect(!launch.contains("--evil"))
        #expect(launch.suffix(2) == ["--session-id", stored])
        await f.agents.stop([agent])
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
        let claudeID = try #require(await f.store.session(session.id)?.agents[0].conversationID)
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

    /// #646: the minted id is a durable write, never write-behind: a crash right after the launch still knows what to resume.
    @Test(.timeLimit(.minutes(1)))
    func theMintedConversationIDIsOnDiskBeforeTheAgentStarts() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(FakeLine.textTurn(sessionID: "00000000-0000-4000-8000-000000000002", reply: "ok"))

        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "go"))
        _ = await waitFor { !f.fake.launches().isEmpty }
        let minted = try #require(f.fake.launches().first?.last)
        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        try await reloaded.load()
        let stored = try #require(await reloaded.session(session.id)?.agents.first)
        #expect(stored.conversationID == minted || stored.previousConversationIDs.contains(minted))
        await f.agents.stop([agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func aNewClaudeSessionIDIsRecordedWithItsPredecessor() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(FakeLine.textTurn(sessionID: "00000000-0000-4000-8000-000000000002", reply: "ok"))
        var events = f.hub.subscribe().makeAsyncIterator()

        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "go"))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)
        let original = try #require(f.fake.launches().first?.last)
        let stored = try #require(await f.store.session(session.id))
        #expect(stored.agents[0].conversationID == "00000000-0000-4000-8000-000000000002")
        #expect(stored.agents[0].previousConversationIDs == [original])
        await f.agents.stop([agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func aPromptMidTurnIsQueuedAndAPlainArchiveIsRefusedWithoutStoppingTheAgent() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(["#await", FakeLine.initialize(), "#await", FakeLine.text("Done"), FakeLine.result("Done")])
        var events = f.hub.subscribe().makeAsyncIterator()

        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "long"))
        _ = await events.statuses(of: session.id, from: .idle, until: .running)
        // Queued, not refused (#148); cancelled again so the turn's end below starts nothing.
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "again"))
        let queued = try #require(await f.agents.queue(of: agent, in: session).items.first)
        #expect(queued.text == "again")
        try await f.manager.queueCancel(QueuedPromptTarget(agentID: agent, id: queued.id))

        for removeWorktree in [false, true] {
            let refused = await #expect(throws: ProtocolError.self) {
                try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: removeWorktree, force: false))
            }
            #expect(refused == ProtocolError(code: .sessionBusy, message: "main's agent is working; interrupt it first or force-archive."))
        }
        #expect(await f.agents.isProcessRunning(agent))
        #expect(await f.store.session(session.id)?.status == .running)

        // The turn can still complete: the agent was never touched.
        try await f.agents.interrupt(agent)  // any stdin line releases the fake's second #await
        #expect(await events.statuses(of: session.id, from: .running, until: .idle) == [.idle])
        await f.agents.stop([agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func aPendingPermissionRequestAlsoRefusesAPlainArchive() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.toolUse(id: "t1", command: "ls"),
                            FakeLine.permission(requestID: "r1", toolUseID: "t1", command: "ls"), "#hang"])
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "list"))
        _ = await events.statuses(of: session.id, from: .idle, until: .waiting)
        #expect(await f.agents.isBusy([agent]))
        let refused = await #expect(throws: ProtocolError.self) {
            try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))
        }
        #expect(refused?.code == .sessionBusy)
        #expect(await f.agents.isProcessRunning(agent))
        await f.agents.stop([agent])
    }

    /// #836: a working agent refuses an `ifIdle` archive `workRunning` untouched; the confirmation's `stopWork` stops it
    /// and archives without `force`.
    @Test(.timeLimit(.minutes(1)))
    func aWorkingAgentRefusesAnIfIdleArchiveAndStopWorkStopsIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(["#await", FakeLine.initialize(), "#hang"])
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "long"))
        _ = await events.statuses(of: session.id, from: .idle, until: .running)

        let ifIdle = SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false, ifIdle: true)
        let refused = await #expect(throws: ProtocolError.self) { try await f.manager.archiveSession(ifIdle) }
        #expect(refused?.code == .workRunning)
        #expect(await f.agents.isProcessRunning(agent))

        let stop = SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false, ifIdle: true, stopWork: true)
        #expect(try await f.manager.archiveSession(stop).status == .archived)
        #expect(!(await f.agents.isProcessRunning(agent)))
    }

    @Test(.timeLimit(.minutes(1)))
    func aForcedArchiveMidTurnStopsTheAgentAndClosesTheConversation() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(["#await", FakeLine.initialize(), "#hang"])
        var events = f.hub.subscribe().makeAsyncIterator()
        let (_, conversation) = try await f.agents.subscribe(agent)
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "long"))
        _ = await events.statuses(of: session.id, from: .idle, until: .running)

        let archived = try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: true))
        #expect(archived.status == .archived)
        #expect(await !f.agents.isProcessRunning(agent))
        // The archive forgets the conversation; its follower saw the turn close before the stream ended.
        var streamed = conversation.makeAsyncIterator()
        let seen = await streamed.collect { if case .turnCompleted = $0 { true } else { false } }
        guard case .turnCompleted? = seen.last else { Issue.record("expected a terminal item"); return }
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusedArchiveLeavesAnIdleAgentRunning() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "dirty", workspace: .newWorktree(branch: nil, baseRef: nil))).session
        guard case let .worktree(path, _, _, _) = session.workspace else { Issue.record("expected worktree"); return }
        let agent = session.agents[0].id
        try f.fake.enqueue(FakeLine.textTurn(reply: "ok"))
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "go"))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)
        #expect(await f.agents.isProcessRunning(agent))
        let items = await f.agents.conversation(of: agent).items.count

        try "wip\n".write(toFile: path + "/wip.txt", atomically: true, encoding: .utf8)
        let refused = await #expect(throws: ProtocolError.self) {
            try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: true, force: false))
        }
        #expect(refused?.code == .workspaceDirty)
        #expect(await f.agents.isProcessRunning(agent))
        #expect(await f.agents.conversation(of: agent).items.count == items)
        #expect(await f.store.session(session.id)?.status == .idle)
        #expect(await f.store.session(session.id)?.agents[0].lastExit == nil)

        // Once clean, the idle agent is stopped and the archive goes through.
        try FileManager.default.removeItem(atPath: path + "/wip.txt")
        let archived = try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: true, force: false))
        #expect(archived.status == .archived)
        #expect(await !f.agents.isProcessRunning(agent))
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test(.timeLimit(.minutes(1)))
    func archivingAnIdleSessionStopsItsAgent() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(FakeLine.textTurn(reply: "ok"))
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "go"))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)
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

    @Test(.timeLimit(.minutes(1)))
    func shutdownStopsRunningAgentsWithoutRecordingTheStop() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(["#await", FakeLine.initialize(), "#hang"])
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "long"))
        _ = await events.statuses(of: session.id, from: .idle, until: .running)

        await f.agents.shutdown()

        #expect(await !f.agents.isProcessRunning(agent))
        let stored = try #require(await f.store.session(session.id))
        #expect(stored.status == .running)
        #expect(stored.agents[0].lastExit == nil)
        let late = await #expect(throws: ProtocolError.self) { try await f.agents.startTurn("x", agent: agent, in: stored, project: try #require(await f.store.project(session.projectID))) }
        #expect(late?.code == .internalError)
    }

    @Test(.timeLimit(.minutes(1)))
    func stoppingTwiceIsSafeAndARacingTurnLeavesNoChildRunning() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(["#await", FakeLine.initialize(), "#hang"])

        let prompt = Task { try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "go")) }
        async let first: Void = f.agents.shutdown()
        async let second: Void = f.agents.shutdown()
        _ = await (first, second)
        _ = try? await prompt.value
        await f.agents.shutdown()

        // A launch that raced ahead of shutdown was stopped with it: the prompt has returned, so no launch is still in
        // flight, and a shut-down supervisor refuses new turns, so nothing can spawn later.
        #expect(await !f.agents.isProcessRunning(agent))
        let stored = try #require(await f.store.session(session.id))
        let late = await #expect(throws: ProtocolError.self) {
            try await f.agents.startTurn("x", agent: agent, in: stored, project: try #require(await f.store.project(session.projectID)))
        }
        #expect(late?.code == .internalError)
        #expect(f.fake.launches().count <= 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func theNextTurnClearsAPreviousCrash() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(["#await", FakeLine.initialize(), "#exit 2"])
        try f.fake.enqueue(FakeLine.textTurn(reply: "back"))
        var events = f.hub.subscribe().makeAsyncIterator()

        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "go"))
        _ = await events.statuses(of: session.id, from: .idle, until: .stopped)
        #expect(await f.store.session(session.id)?.agents[0].lastExit?.reason == .crashed)

        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "again"))
        #expect(await events.statuses(of: session.id, from: .stopped, until: .idle) == [.running, .idle])
        let stored = try #require(await f.store.session(session.id))
        #expect(stored.agents[0].lastExit == nil)
        #expect(stored.agents[0].turn == nil)
        await f.agents.stop([agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func anExpectedExitClearsTheTurnButRecordsNoFailure() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        // Idle, then a clean exit: the runner reports it as `.exited(nil)`, exactly as it does an idle retirement (whose
        // shortest configurable timeout, 30 s, is too long for a test; `AgentRunnerTests` covers the retirement itself).
        try f.fake.enqueue(FakeLine.textTurn(reply: "ok") + ["#exit 0"])
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "go"))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)
        #expect(await TerminalProbe.eventually { await !f.agents.isProcessRunning(agent) })
        await f.agents.stop([agent]) // returns once every update so far has been recorded
        var stored = try #require(await f.store.session(session.id))
        #expect(stored.agents[0].lastExit == nil)
        #expect(stored.agents[0].turn == nil)
        #expect(stored.status == .idle)
        #expect(stored.unread, "an idle exit leaves the finished turn unread")

        // Mid-turn, a stop's `.exited(nil)` ends the turn without a failure either.
        try f.fake.enqueue(["#await", FakeLine.initialize(), "#hang"])
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "long"))
        _ = await events.statuses(of: session.id, from: .idle, until: .running)
        await f.agents.stop([agent])
        stored = try #require(await f.store.session(session.id))
        #expect(stored.agents[0].lastExit == nil)
        #expect(stored.agents[0].turn == nil)
        #expect(stored.status == .idle)
    }

    @Test func transcriptTailsKeepWholeLinesOnly() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "t.jsonl")
        // Offsets: "line1\n" 0..<6, "line2\n" 6..<12, "line3\n" 12..<18.
        try Data("line1\nline2\nline3\n".utf8).write(to: url)
        #expect(ClaudeTranscripts.readTail(of: url, limit: 18) == Data("line1\nline2\nline3\n".utf8))
        #expect(ClaudeTranscripts.readTail(of: url, limit: 100) == Data("line1\nline2\nline3\n".utf8))
        // A cut exactly at a line start keeps that line.
        #expect(ClaudeTranscripts.readTail(of: url, limit: 12) == Data("line2\nline3\n".utf8))
        // A cut inside a line drops its fragment.
        #expect(ClaudeTranscripts.readTail(of: url, limit: 13) == Data("line2\nline3\n".utf8))
        #expect(ClaudeTranscripts.readTail(of: url, limit: 11) == Data("line3\n".utf8))
        // A last line longer than the limit leaves nothing whole to show.
        #expect(ClaudeTranscripts.readTail(of: url, limit: 4).isEmpty)
        // So does an unterminated last line (a write in progress) longer than the limit: never a fragment.
        try Data("line1\nunterminated-line".utf8).write(to: url)
        #expect(ClaudeTranscripts.readTail(of: url, limit: 8).isEmpty)
        #expect(ClaudeTranscripts.readTail(of: temp.url.appending(path: "missing.jsonl")).isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aTurnStartedBeforeShutdownButLaunchedAfterNeverSpawnsClaude() async throws {
        let gate = EnvironmentGate()
        let f = try await ManagerFixture.make(environment: { await gate.environment() })
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(FakeLine.textTurn(reply: "never"))
        await gate.arm(home: f.temp.url.path)

        let prompt = Task { try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "go")) }
        await gate.waitUntilEntered()
        await f.agents.shutdown()
        await gate.release()

        let error = await #expect(throws: ProtocolError.self) { try await prompt.value }
        #expect(error?.code == .internalError)
        #expect(f.fake.launches().isEmpty)
        #expect(await !f.agents.isProcessRunning(agent))
        #expect(try #require(await f.store.session(session.id)).status == .idle)
    }

    @Test(.timeLimit(.minutes(1)))
    func subscribingRebuildsTheConversationFromTheTranscript() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try await f.store.updateSession(session.id) { $0.agents[0].conversationID = "00000000-0000-4000-8000-000000000002" }
        let transcript = f.transcriptURL(for: "00000000-0000-4000-8000-000000000002")
        try FileManager.default.createDirectory(at: transcript.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: ClaudeFixtures.url("transcript-interrupt-then-deny"), to: transcript)

        let (snapshot, _) = try await f.agents.subscribe(agent)
        let prompts = snapshot.conversation.items.compactMap { if case let .user(message) = $0 { message.text } else { nil } }
        #expect(prompts.first == "Write a 400-word story about a lighthouse.")
        #expect(prompts.count == 4)
        #expect(snapshot.seq == 0)
    }

    @Test func transcriptTailsStartAtALineBoundary() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "t.jsonl")
        try Data("line1\nline2\nline3\n".utf8).write(to: url)
        #expect(ClaudeTranscripts.readTail(of: url, limit: 10) == Data("line3\n".utf8))
        #expect(ClaudeTranscripts.readTail(of: url) == Data("line1\nline2\nline3\n".utf8))
    }
}

/// Holds `AgentSupervisor.startTurn` inside its environment lookup so a test can shut down mid-start.
private actor EnvironmentGate {
    private var home: String?
    private var entered = false
    private var released = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func arm(home: String) { self.home = home }

    func environment() async -> [String: String] {
        guard let home else { return ["PATH": "/usr/bin:/bin", "HOME": NSTemporaryDirectory()] }
        entered = true
        enteredWaiters.forEach { $0.resume() }
        enteredWaiters = []
        if !released { await withCheckedContinuation { releaseWaiters.append($0) } }
        return ["PATH": "/usr/bin:/bin", "HOME": home]
    }

    /// Returns once `environment()` was entered, or once the caller is cancelled (#496).
    func waitUntilEntered() async {
        guard !entered else { return }
        await withTaskCancellationHandler {
            await withCheckedContinuation { enteredWaiters.append($0) }
        } onCancel: {
            Task { await self.wakeEnteredWaiters() }
        }
    }

    private func wakeEnteredWaiters() {
        enteredWaiters.forEach { $0.resume() }
        enteredWaiters = []
    }

    func release() {
        released = true
        releaseWaiters.forEach { $0.resume() }
        releaseWaiters = []
    }
}

extension AsyncStream<SequencedEvent>.Iterator {
    /// The states of agent `id` in `session` after each session upsert, up to and including the first one `stop` accepts.
    mutating func agentStates(of id: AgentID, in session: SessionID, until stop: (Agent) -> Bool) async -> [Agent] {
        var seen: [Agent] = []
        while let event = await next() {
            guard case let .sessionUpserted(upserted) = event.event, upserted.id == session,
                  let agent = upserted.agents.first(where: { $0.id == id }) else { continue }
            seen.append(agent)
            if stop(agent) { break }
        }
        return seen
    }
}

/// `Agent.turnStartedAt` and `Agent.pendingRequest`: what the sidebar shows about a running or blocked agent.
@Suite(.timeLimit(.minutes(1))) struct AgentSupervisorPendingTests {
    private static func question(requestID: String) -> String {
        #"{"type":"control_request","request_id":"\#(requestID)","request":{"subtype":"can_use_tool","tool_name":"AskUserQuestion","input":{"questions":[{"question":"Tea or coffee?","header":"Drink","options":[{"label":"Tea","description":"Pick tea"}],"multiSelect":false}]},"tool_use_id":"tq"}}"#
    }

    private static func cancel(requestID: String) -> String {
        #"{"type":"control_cancel_request","request_id":"\#(requestID)"}"#
    }

    @Test(.timeLimit(.minutes(1)))
    func turnStartedAtIsSetOnTurnStartKeptWhileWaitingAndClearedOnTurnEnd() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue([
            "#await", FakeLine.initialize(),
            FakeLine.toolUse(id: "t1", command: "ls"),
            FakeLine.permission(requestID: "r1", toolUseID: "t1", command: "ls"),
            "#await",
            FakeLine.result("done"),
        ])
        var events = f.hub.subscribe().makeAsyncIterator()

        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "list"))
        let toWaiting = await events.agentStates(of: agent, in: session.id) { $0.turn == .waiting }
        #expect(toWaiting.first { $0.turn != nil }?.turn == .running)
        #expect(toWaiting.filter { $0.turn != nil }.allSatisfy { $0.turnStartedAt == ManagerFixture.now })
        try await f.agents.respond(to: "r1", from: agent, with: .allow)
        let toIdle = await events.agentStates(of: agent, in: session.id) { $0.turn == nil }
        #expect(toIdle.dropLast().allSatisfy { $0.turnStartedAt == ManagerFixture.now })
        #expect(toIdle.last?.turnStartedAt == nil)
        #expect(await f.store.session(session.id)?.agents[0].turnStartedAt == nil)
        await f.agents.stop([agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func aPermissionRequestPublishesASummaryAndAnsweringClearsIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue([
            "#await", FakeLine.initialize(),
            FakeLine.toolUse(id: "t1", command: "ls -la"),
            FakeLine.permission(requestID: "r1", toolUseID: "t1", command: "ls -la"),
            "#await",
            FakeLine.toolResult(toolUseID: "t1", content: "a.txt"),
            "#await",
        ])
        var events = f.hub.subscribe().makeAsyncIterator()

        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "list"))
        let waiting = await events.agentStates(of: agent, in: session.id) { $0.turn == .waiting }
        #expect(waiting.last?.pendingRequest == PendingRequestSummary(requestID: "r1", kind: .approval, tool: "Bash", detail: "ls -la", count: 1))
        try await f.agents.respond(to: "r1", from: agent, with: .allow)
        let after = await events.agentStates(of: agent, in: session.id) { $0.turn == .running && $0.pendingRequest == nil }
        #expect(after.last?.pendingRequest == nil)
        await f.agents.stop([agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func twoPendingRequestsReportCountTwoAndTheFirst() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue([
            "#await", FakeLine.initialize(),
            FakeLine.permission(requestID: "r1", toolUseID: "t1", command: "first"),
            FakeLine.permission(requestID: "r2", toolUseID: "t2", command: "second"),
            "#await",
            "#await",
        ])
        var events = f.hub.subscribe().makeAsyncIterator()

        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "go"))
        let both = await events.agentStates(of: agent, in: session.id) { $0.pendingRequest?.count == 2 }
        #expect(both.last?.pendingRequest?.requestID == "r1")
        #expect(both.last?.pendingRequest?.detail == "first")
        // Answering the first leaves the second as the summary.
        try await f.agents.respond(to: "r1", from: agent, with: .allow)
        let rest = await events.agentStates(of: agent, in: session.id) { $0.pendingRequest?.requestID == "r2" }
        #expect(rest.last?.pendingRequest?.count == 1)
        #expect(rest.last?.turn == .waiting)
        await f.agents.stop([agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func aCancelledRequestClearsTheSummary() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue([
            "#await", FakeLine.initialize(),
            FakeLine.permission(requestID: "r1", toolUseID: "t1", command: "ls"),
            "#waitfile go",
            Self.cancel(requestID: "r1"),
            "#await",
        ])
        var events = f.hub.subscribe().makeAsyncIterator()

        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "go"))
        let waiting = await events.agentStates(of: agent, in: session.id) { $0.pendingRequest != nil }
        #expect(waiting.last?.pendingRequest?.requestID == "r1")
        try f.fake.touch("go")
        let after = await events.agentStates(of: agent, in: session.id) { $0.turn == .running && $0.pendingRequest == nil }
        #expect(after.last?.turn == .running)
        await f.agents.stop([agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func aQuestionRequestIsKindQuestion() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(["#await", FakeLine.initialize(), Self.question(requestID: "q1"), "#await"])
        var events = f.hub.subscribe().makeAsyncIterator()

        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "ask"))
        let waiting = await events.agentStates(of: agent, in: session.id) { $0.pendingRequest != nil }
        let summary = try #require(waiting.last?.pendingRequest)
        #expect(summary.kind == .question)
        #expect(summary.tool == "AskUserQuestion")
        #expect(summary.requestID == "q1")
        #expect(summary.detail == "Tea or coffee?")
        await f.agents.stop([agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func exitClearsBothFields() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue([
            "#await", FakeLine.initialize(),
            FakeLine.permission(requestID: "r1", toolUseID: "t1", command: "ls"),
            "#waitfile go",
            "#exit 2",
        ])
        var events = f.hub.subscribe().makeAsyncIterator()

        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "go"))
        _ = await events.agentStates(of: agent, in: session.id) { $0.pendingRequest != nil }
        try f.fake.touch("go")
        let ended = await events.agentStates(of: agent, in: session.id) { $0.lastExit != nil }
        #expect(ended.last?.turnStartedAt == nil)
        #expect(ended.last?.pendingRequest == nil)
        let stored = try #require(await f.store.session(session.id)?.agents[0])
        #expect(stored.turnStartedAt == nil && stored.pendingRequest == nil)
    }

    @Test func aDaemonRestartLeavesNoStaleTurnStartOrPendingRequest() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let created = try await f.rootSession()
        let stale = PendingRequestSummary(requestID: "r1", kind: .approval, tool: "Bash", detail: "ls", count: 1)
        _ = try await f.store.updateSession(created.id) {
            $0.status = .waiting
            $0.agents[0].conversationID = "c1"
            $0.agents[0].turn = .waiting
            $0.agents[0].turnStartedAt = ManagerFixture.now
            $0.agents[0].pendingRequest = stale
        }

        try await f.manager.reconcile()
        let restored = try #require(await f.store.session(created.id)?.agents[0])
        #expect(restored.turn == nil)
        #expect(restored.turnStartedAt == nil)
        #expect(restored.pendingRequest == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aLongDetailIsTruncatedTo120() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let command = String(repeating: "x", count: 300)
        try f.fake.enqueue([
            "#await", FakeLine.initialize(),
            FakeLine.permission(requestID: "r1", toolUseID: "t1", command: command),
            "#await",
        ])
        var events = f.hub.subscribe().makeAsyncIterator()

        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "go"))
        let waiting = await events.agentStates(of: agent, in: session.id) { $0.pendingRequest != nil }
        let detail = try #require(waiting.last?.pendingRequest?.detail)
        #expect(detail.count == 120)
        #expect(detail.hasSuffix("…"))
        await f.agents.stop([agent])
    }

    @Test func summaryUsesTheDescriptionBeforeTheCommandAndIsNilForNoRequests() {
        let described = PermissionRequest(
            id: "a", toolName: "Bash", toolUseID: nil, input: .object(["command": .string("rm x")]), description: "Remove x", questions: nil
        )
        #expect(PendingRequestSummary.make(from: [described])?.detail == "Remove x")
        let bare = PermissionRequest(id: "b", toolName: "Read", toolUseID: nil, input: .object([:]), description: nil, questions: nil)
        #expect(PendingRequestSummary.make(from: [bare])?.detail == nil)
        #expect(PendingRequestSummary.make(from: []) == nil)
    }
}

@Suite(.timeLimit(.minutes(1))) struct DeliveryQueuePendingTests {
    private func drain(_ queue: DeliveryQueue) async -> [AgentRunnerUpdate] {
        queue.finish()
        var out: [AgentRunnerUpdate] = []
        while let item = await queue.next() { if case let .update(update) = item { out.append(update) } }
        return out
    }

    @Test func aLaterSummaryReplacesAnUndeliveredEarlierOne() async {
        let queue = DeliveryQueue()
        let first = PendingRequestSummary(requestID: "r1", kind: .approval, tool: "Bash", detail: nil, count: 1)
        let second = PendingRequestSummary(requestID: "r1", kind: .approval, tool: "Bash", detail: nil, count: 2)
        queue.push(.pendingRequest(first))
        queue.push(.pendingRequest(second))
        #expect(await drain(queue) == [.pendingRequest(second)])
    }

    @Test func aSummaryIsNeverReorderedAcrossTurnEnded() async {
        let queue = DeliveryQueue()
        let summary = PendingRequestSummary(requestID: "r1", kind: .approval, tool: "Bash", detail: nil, count: 1)
        queue.push(.pendingRequest(summary))
        queue.push(.turnEnded(succeeded: true))
        queue.push(.pendingRequest(nil))
        #expect(await drain(queue) == [.pendingRequest(summary), .turnEnded(succeeded: true), .pendingRequest(nil)])
    }

    @Test func aFloodOfRaisesAndCancelsStaysBounded() async {
        let queue = DeliveryQueue()
        for count in 1 ... 1000 {
            queue.push(.pendingRequest(PendingRequestSummary(requestID: "r", kind: .approval, tool: "Bash", detail: nil, count: count)))
            queue.push(.waitingForUser)
        }
        #expect(queue.count <= 2)
        queue.push(.pendingRequest(nil))
        queue.push(.resumed)
        #expect(await drain(queue) == [.pendingRequest(nil)])
    }
}
