import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Prompts sent during a turn queue, and each successful turn starts the next (#148).
@Suite(.timeLimit(.minutes(1))) struct QueuedPromptDispatchTests {
    /// A first turn that runs until `r1` exists, then answers "one"; each later prompt gets its own reply ("two", "three",
    /// ...), a turn held until `r<n>` exists where `holds` lists it.
    private static func scenario(replies: [String] = ["two", "three", "four"], holds: Set<Int> = []) -> [String] {
        var steps = ["#await", FakeLine.initialize(), "#waitfile r1", FakeLine.text("one"), FakeLine.result("one")]
        for (offset, reply) in replies.enumerated() {
            let turn = offset + 2
            steps.append("#await")
            if holds.contains(turn) { steps.append("#waitfile r\(turn)") }
            steps += [FakeLine.text(reply, messageID: "msg_\(turn)"), FakeLine.result(reply)]
        }
        return steps
    }

    /// A first turn that runs until it is interrupted (any stdin line releases its second `#await`), then the replies.
    private static func interruptible(replies: [String] = ["two", "three"], holds: Set<Int> = []) -> [String] {
        var steps = ["#await", FakeLine.initialize(), "#await", FakeLine.interrupted]
        for (offset, reply) in replies.enumerated() {
            let turn = offset + 2
            steps.append("#await")
            if holds.contains(turn) { steps.append("#waitfile r\(turn)") }
            steps += [FakeLine.text(reply, messageID: "msg_\(turn)"), FakeLine.result(reply)]
        }
        return steps
    }

    private struct Rig {
        let f: ManagerFixture
        let session: Session
        var agent: AgentID { session.agents[0].id }

        func prompt(_ text: String) async throws {
            try await f.manager.prompt(AgentPromptParams(agentID: agent, text: text))
        }

        /// The first prompt, once the fake has read it (so a stop right after can't kill it before it logs anything).
        func start(_ text: String = "one") async throws {
            try await prompt(text)
            #expect(await eventually { sentPrompts() == [text] })
        }

        func queue() async -> PromptQueue { await f.agents.queue(of: agent, in: session) }

        func queuedTexts() async -> [String] { await queue().items.map(\.text) }

        /// The prompts the conversation shows, in order (a queued prompt shows only once dispatched).
        func shownPrompts() async -> [String] {
            await f.agents.conversation(of: agent).items.compactMap { if case .user(let message) = $0 { message.text } else { nil } }
        }

        /// The prompts Claude was sent, in order.
        func sentPrompts() -> [String] {
            f.fake.userLines().compactMap { line in
                guard let data = line.data(using: .utf8),
                      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let message = object["message"] as? [String: Any] else { return nil }
                return message["content"] as? String
            }
        }

        func eventually(_ condition: @Sendable () async -> Bool) async -> Bool {
            await TerminalProbe.eventually(condition)
        }

        func target(_ id: String) -> QueuedPromptTarget { QueuedPromptTarget(agentID: agent, id: id) }

        func stop() async { await f.agents.stop([agent]) }
    }

    private func rig(_ steps: [String]) async throws -> Rig {
        let f = try await ManagerFixture.make(recordTurns: true)
        try f.fake.enqueue(steps)
        return Rig(f: f, session: try await f.rootSession())
    }

    private func expectError(_ code: ProtocolError.Code, _ body: () async throws -> Void, sourceLocation: SourceLocation = #_sourceLocation) async {
        let error = await #expect(throws: ProtocolError.self, sourceLocation: sourceLocation) { try await body() }
        #expect(error?.code == code, sourceLocation: sourceLocation)
    }

    // 1
    @Test(.timeLimit(.minutes(1)))
    func aPromptDuringATurnIsQueuedNotRefused() async throws {
        let r = try await rig(Self.scenario())
        defer { r.f.temp.remove() }
        let (_, stream) = try await r.f.agents.subscribe(r.agent)
        try await r.start()
        #expect(await r.f.agents.isInTurn(r.agent))
        try await r.prompt("two")
        var events = stream.makeAsyncIterator()
        var published: PromptQueue?
        while published == nil, let streamed = await events.next() {
            if case .queueChanged(let queue) = streamed.event { published = queue }
        }
        #expect(published?.items.map(\.text) == ["two"])
        #expect(published?.paused == false)
        #expect(await r.shownPrompts() == ["one"])
        #expect(r.sentPrompts() == ["one"])
        await r.stop()
    }

    // 2
    @Test(.timeLimit(.minutes(1)))
    func eachSuccessfulTurnStartsTheNextQueuedPromptInOrder() async throws {
        let r = try await rig(Self.scenario(holds: [2]))
        defer { r.f.temp.remove() }
        let (_, stream) = try await r.f.agents.subscribe(r.agent)
        try await r.start()
        try await r.prompt("two")
        try await r.prompt("three")
        #expect(await r.queuedTexts() == ["two", "three"])
        try r.f.fake.touch("r1")
        // The head became the next turn: its prompt shows, the queue holds the rest.
        var events = stream.makeAsyncIterator()
        var dispatched = false
        while !dispatched, let streamed = await events.next() {
            if case .userMessage(let message) = streamed.event, message.text == "two" { dispatched = true }
        }
        #expect(dispatched)
        #expect(await r.eventually { await r.queuedTexts() == ["three"] })
        #expect(await r.shownPrompts() == ["one", "two"])
        #expect(await r.eventually { r.sentPrompts() == ["one", "two"] })
        try r.f.fake.touch("r2")
        #expect(await r.eventually { await r.shownPrompts() == ["one", "two", "three"] })
        #expect(await r.eventually { await r.queue() == PromptQueue() })
        #expect(await r.eventually { await !r.f.agents.isInTurn(r.agent) })
        #expect(await r.eventually { r.sentPrompts() == ["one", "two", "three"] })
        #expect(r.f.fake.launches().count == 1)
        await r.stop()
    }

    // 3
    @Test(.timeLimit(.minutes(1)))
    func anInterruptedTurnPausesTheQueue() async throws {
        let r = try await rig(Self.interruptible())
        defer { r.f.temp.remove() }
        try await r.start()
        try await r.prompt("two")
        try await r.f.agents.interrupt(r.agent)
        #expect(await r.eventually { await r.queue().paused })
        #expect(await r.queuedTexts() == ["two"])
        #expect(await !r.f.agents.isInTurn(r.agent))
        #expect(await r.shownPrompts() == ["one"])
        #expect(r.sentPrompts() == ["one"])
        await r.stop()
    }

    // 4
    @Test(.timeLimit(.minutes(1)), arguments: ["error", "crash"])
    func aFailedOrCrashedTurnPausesTheQueue(ending: String) async throws {
        let end = ending == "error" ? [FakeLine.errorResult("boom")] : ["#stderr boom", "#exit 1"]
        let r = try await rig(["#await", FakeLine.initialize(), "#waitfile r1"] + end)
        defer { r.f.temp.remove() }
        try await r.start()
        try await r.prompt("two")
        try r.f.fake.touch("r1")
        #expect(await r.eventually { await r.queue().paused })
        #expect(await r.queuedTexts() == ["two"])
        #expect(await r.shownPrompts() == ["one"])
        #expect(r.sentPrompts() == ["one"])
        #expect(r.f.fake.launches().count == 1)
        await r.stop()
    }

    // 5
    @Test(.timeLimit(.minutes(1)))
    func aUsageLimitPausesTheQueue() async throws {
        let r = try await rig([
            "#await", FakeLine.initialize(), "#waitfile r1",
            FakeLine.rateLimit(status: "rejected", type: "five_hour", resetsAt: 1_792_003_600),
            FakeLine.limitResult(text: "You've hit your limit · resets 3am", status: 429),
        ])
        defer { r.f.temp.remove() }
        try await r.start()
        try await r.prompt("two")
        try r.f.fake.touch("r1")
        #expect(await r.eventually { await r.queue().paused })
        #expect(await r.queuedTexts() == ["two"])
        #expect(r.sentPrompts() == ["one"])
        await r.stop()
    }

    // 6
    @Test(.timeLimit(.minutes(1)))
    func aNewPromptWhilePausedAndIdleResumesWithTheOldestFirst() async throws {
        let r = try await rig(Self.interruptible(holds: [2]))
        defer { r.f.temp.remove() }
        try await r.start()
        try await r.prompt("two")
        try await r.f.agents.interrupt(r.agent)
        #expect(await r.eventually { await r.queue().paused })
        try await r.prompt("three")
        #expect(await r.queuedTexts() == ["three"])
        #expect(await r.queue().paused == false)
        #expect(await r.shownPrompts() == ["one", "two"])
        #expect(await r.eventually { r.sentPrompts() == ["one", "two"] })
        #expect(await r.f.agents.isInTurn(r.agent))
        await r.stop()
    }

    // 7
    @Test(.timeLimit(.minutes(1)))
    func sendNowDuringATurnInterruptsAndMakesThatPromptTheNextTurn() async throws {
        let r = try await rig(Self.interruptible(replies: ["three", "two"], holds: [2]))
        defer { r.f.temp.remove() }
        try await r.start()
        try await r.prompt("two")
        try await r.prompt("three")
        let third = try #require(await r.queue().items.last)
        try await r.f.manager.queueSendNow(r.target(third.id))
        #expect(try await r.f.fake.waitForStdinLine(containing: #""subtype":"interrupt""#) != nil)
        #expect(await r.eventually { await r.shownPrompts() == ["one", "three"] })
        #expect(await r.eventually { await r.queuedTexts() == ["two"] })
        #expect(await r.queue().paused == false)
        #expect(await r.f.manager.sendNowArmed.isEmpty)
        #expect(await r.eventually { r.sentPrompts() == ["one", "three"] })
        // The sent-now turn ending successfully starts the one left.
        try r.f.fake.touch("r2")
        #expect(await r.eventually { await r.shownPrompts() == ["one", "three", "two"] })
        #expect(await r.eventually { await r.queue().isEmpty })
        await r.stop()
    }

    // 8
    @Test(.timeLimit(.minutes(1)))
    func sendNowWhileIdleAndPausedStartsThatPromptNow() async throws {
        let r = try await rig(Self.interruptible(replies: ["three", "two"], holds: [2]))
        defer { r.f.temp.remove() }
        try await r.start()
        try await r.prompt("two")
        try await r.prompt("three")
        try await r.f.agents.interrupt(r.agent)
        #expect(await r.eventually { await r.queue().paused })
        let third = try #require(await r.queue().items.last)
        try await r.f.manager.queueSendNow(r.target(third.id))
        #expect(await r.shownPrompts() == ["one", "three"])
        #expect(await r.queuedTexts() == ["two"])
        #expect(await r.queue().paused == false)
        #expect(await r.f.agents.isInTurn(r.agent))
        await r.stop()
    }

    // 9
    @Test(.timeLimit(.minutes(1)))
    func cancelAndTakeRemoveAPromptAndUnknownOrDispatchedIDsAreNotFound() async throws {
        let r = try await rig(Self.scenario(holds: [2]))
        defer { r.f.temp.remove() }
        try await r.start()
        for text in ["a", "b", "c"] { try await r.prompt(text) }
        let ids = await r.queue().items.map(\.id)
        #expect(try await r.f.manager.queueTake(r.target(ids[1])) == QueueTaken(text: "b"))
        try await r.f.manager.queueCancel(r.target(ids[0]))
        #expect(await r.queuedTexts() == ["c"])
        await expectError(.notFound) { try await r.f.manager.queueCancel(r.target("nope")) }
        await expectError(.notFound) { _ = try await r.f.manager.queueTake(r.target("nope")) }
        await expectError(.notFound) { try await r.f.manager.queueSendNow(r.target("nope")) }
        await expectError(.notFound) { _ = try await r.f.manager.queueTake(r.target(ids[1])) }
        // "c" becomes the next turn: it is no longer queued.
        try r.f.fake.touch("r1")
        #expect(await r.eventually { await r.shownPrompts() == ["one", "c"] })
        await expectError(.notFound) { _ = try await r.f.manager.queueTake(r.target(ids[2])) }
        await expectError(.notFound) { try await r.f.manager.queueCancel(r.target(ids[2])) }
        await r.stop()
    }

    // 9 (a paused queue emptied by a cancel is no longer paused)
    @Test(.timeLimit(.minutes(1)))
    func removingTheLastPromptClearsPaused() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let item = QueuedPrompt(id: "q1", text: "later", queuedAt: ManagerFixture.now)
        await f.agents.mutateQueue(agent, in: session) { $0 = PromptQueue(items: [item, QueuedPrompt(id: "q2", text: "x", queuedAt: ManagerFixture.now)], paused: true) }
        try await f.manager.queueCancel(QueuedPromptTarget(agentID: agent, id: "q2"))
        #expect(await f.agents.queue(of: agent, in: session) == PromptQueue(items: [item], paused: true))
        #expect(try await f.manager.queueTake(QueuedPromptTarget(agentID: agent, id: "q1")) == QueueTaken(text: "later"))
        #expect(await f.agents.queue(of: agent, in: session) == PromptQueue())
        #expect(f.fake.launches().isEmpty)
    }

    // 10
    @Test(.timeLimit(.minutes(1)))
    func aFullQueueRefusesAnotherPrompt() async throws {
        let r = try await rig(Self.scenario())
        defer { r.f.temp.remove() }
        try await r.start()
        for index in 1 ... PromptQueue.maxItems { try await r.prompt("p\(index)") }
        let full = await r.queue()
        let error = await #expect(throws: ProtocolError.self) { try await r.prompt("too many") }
        #expect(error == ProtocolError(code: .invalidRequest, message: "The queue is full (20 messages)"))
        #expect(await r.queue() == full)
        #expect(full.items.count == 20)
        await r.stop()
    }

    // 11 (and review M3: the request that triggered the dispatch answers with the start's error)
    @Test(.timeLimit(.minutes(1)))
    func aDispatchThatCannotLaunchPutsThePromptBackPausesAndFailsItsRequest() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        // After the create, which refuses a provider that can't run.
        try ManagerFixture.writeConfig(paths: f.paths, fake: f.fake, claudeHome: f.claudeHome, binaryPath: "/nonexistent/claude")
        let agent = session.agents[0].id
        let item = QueuedPrompt(id: "q1", text: "later", queuedAt: ManagerFixture.now)
        await f.agents.mutateQueue(agent, in: session) { $0 = PromptQueue(items: [item], paused: true) }
        // Send now while idle: the start fails, and so does the request.
        await expectError(.launchFailed) { try await f.manager.queueSendNow(QueuedPromptTarget(agentID: agent, id: "q1")) }
        #expect(await f.agents.queue(of: agent, in: session) == PromptQueue(items: [item], paused: true))
        #expect(await f.store.session(session.id)?.agents[0].lastExit?.reason == .launchFailed)
        // A new prompt resumes the paused queue and tries the head again: that fails the same way, the prompt answers with
        // it and leaves the queue (the composer keeps its text), and the head waits paused.
        await expectError(.launchFailed) { try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "newer")) }
        #expect(await f.agents.queue(of: agent, in: session) == PromptQueue(items: [item], paused: true))
        #expect(await f.agents.conversation(of: agent).items.isEmpty)
        // Through the request handler, both answer the failure rather than `.accepted`.
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        for request in [Request.agentQueueSendNow(QueuedPromptTarget(agentID: agent, id: "q1")), .agentPrompt(AgentPromptParams(agentID: agent, text: "again"))] {
            guard case let .failure(error) = await handler.handle(request) else {
                Issue.record("expected a failure for \(request.method)"); continue
            }
            #expect(error.code == .launchFailed)
        }
        #expect(await f.agents.queue(of: agent, in: session) == PromptQueue(items: [item], paused: true))
    }

    // Review M3: a prompt that joins a running turn's queue just as the turn ends starts the head itself; when that start
    // fails, the prompt fails with it and isn't left queued.
    @Test(.timeLimit(.minutes(1)))
    func aPromptWhoseOwnDispatchFailsIsNotLeftQueued() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let item = QueuedPrompt(id: "q1", text: "later", queuedAt: ManagerFixture.now)
        await f.agents.mutateQueue(agent, in: session) { $0 = PromptQueue(items: [item], paused: true) }
        // An account pin to an account that no longer exists: refused before any launch.
        try await f.store.updateSession(session.id) { $0.accountID = "gone" }
        await expectError(.accountUnavailable) { try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "newer")) }
        #expect(await f.agents.queue(of: agent, in: session) == PromptQueue(items: [item], paused: true))
        await expectError(.accountUnavailable) { try await f.manager.queueSendNow(QueuedPromptTarget(agentID: agent, id: "q1")) }
        #expect(await f.agents.queue(of: agent, in: session) == PromptQueue(items: [item], paused: true))
        #expect(f.fake.launches().isEmpty)
    }

    // Review I1: the queue's text budget refuses a prompt that would overflow it and leaves the queue as it was.
    @Test(.timeLimit(.minutes(1)))
    func aPromptPastTheQueuesTextBudgetIsRefused() async throws {
        let r = try await rig(Self.scenario())
        defer { r.f.temp.remove() }
        try await r.start()
        try await r.prompt(String(repeating: "a", count: PromptQueue.maxTotalTextBytes - 1))
        let before = await r.queue()
        let error = await #expect(throws: ProtocolError.self) { try await r.prompt("bc") }
        #expect(error == AgentSupervisor.tooLongToQueue)
        #expect(error?.code == .invalidRequest)
        #expect(await r.queue() == before)
        // What still fits is queued.
        try await r.prompt("b")
        #expect(await r.queue().textBytes == PromptQueue.maxTotalTextBytes)
        #expect(await r.queue().items.count == 2)
        await r.stop()
    }

    // Review M2: Send now arms for its own prompt. When that prompt leaves the queue (cancelled or taken) before the
    // interrupted turn ends, the end dispatches nothing: the queue pauses, as after any interrupt.
    @Test(.timeLimit(.minutes(1)), arguments: ["cancel", "take"])
    func aSendNowWhosePromptLeftTheQueueDispatchesNothing(removal: String) async throws {
        let r = try await rig(["#await", FakeLine.initialize(), "#await", "#waitfile r1", FakeLine.interrupted])
        defer { r.f.temp.remove() }
        try await r.start()
        try await r.prompt("two")
        try await r.prompt("three")
        let third = try #require(await r.queue().items.last)
        try await r.f.manager.queueSendNow(r.target(third.id))
        #expect(try await r.f.fake.waitForStdinLine(containing: #""subtype":"interrupt""#) != nil)
        #expect(await r.f.manager.sendNowArmed[r.agent] == third.id)
        if removal == "cancel" {
            try await r.f.manager.queueCancel(r.target(third.id))
        } else {
            #expect(try await r.f.manager.queueTake(r.target(third.id)) == QueueTaken(text: "three"))
        }
        try r.f.fake.touch("r1")
        #expect(await r.eventually { await r.queue().paused })
        #expect(await r.queuedTexts() == ["two"])
        #expect(await r.f.manager.sendNowArmed.isEmpty)
        #expect(await !r.f.agents.isInTurn(r.agent))
        #expect(await r.shownPrompts() == ["one"])
        #expect(r.sentPrompts() == ["one"])
        await r.stop()
    }

    // 12
    @Test(.timeLimit(.minutes(1)))
    func aTurnSettlingDuringAHandOffNeverDispatches() async throws {
        let r = try await rig(Self.scenario())
        defer { r.f.temp.remove() }
        try await r.start()
        try await r.prompt("two")
        // The conversation went to a terminal meanwhile (as a hand-off records it).
        try await r.f.store.updateSession(r.session.id) { $0.agents[0].mode = .terminal }
        try r.f.fake.touch("r1")
        #expect(await r.eventually { await r.queue().paused })
        #expect(await r.queuedTexts() == ["two"])
        #expect(r.sentPrompts() == ["one"])
        let id = try #require(await r.queue().items.first?.id)
        await expectError(.inTerminal) { try await r.f.manager.queueSendNow(r.target(id)) }
        #expect(await r.queuedTexts() == ["two"])
        await r.stop()
    }

    // 13
    @Test(.timeLimit(.minutes(1)))
    func archivingDropsTheQueueAndNothingIsDispatchedAfterwards() async throws {
        let r = try await rig(Self.scenario())
        defer { r.f.temp.remove() }
        let settles = SettleCounter()
        await settles.install(on: r.f)
        try await r.start()
        try await r.prompt("two")
        let log = PromptQueueLog(directory: r.f.paths.projectDirectory(r.session.projectID).appending(path: "queue", directoryHint: .isDirectory))
        let file = try #require(log.url(for: r.agent))
        #expect(FileManager.default.fileExists(atPath: file.path))
        _ = try await r.f.manager.archiveSession(SessionArchiveParams(sessionID: r.session.id, removeWorktree: false, force: true))
        #expect(!FileManager.default.fileExists(atPath: file.path))
        // The stopped turn's settle has been handled (the archive's stop reports the exit before it returns).
        #expect(await r.eventually { await settles.count == 1 })
        #expect(r.sentPrompts() == ["one"])
        #expect(r.f.fake.launches().count == 1)
        #expect(await !r.f.agents.isInTurn(r.agent))
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    // 14
    @Test(.timeLimit(.minutes(1)))
    func aRestartLoadsTheQueuePausedAndStartsNothing() async throws {
        let r = try await rig(Self.scenario())
        defer { r.f.temp.remove() }
        try await r.start()
        try await r.prompt("two")
        try await r.prompt("three")
        await r.f.agents.shutdown()
        let f = r.f
        let home = f.temp.url.path
        let agents = AgentSupervisor(
            store: f.store, accounts: f.accounts, configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()),
            environment: { ["PATH": "/usr/bin:/bin", "HOME": home] }, now: { ManagerFixture.now }, paths: f.paths
        )
        let manager = SessionManager(
            store: f.store, worktrees: WorktreeService(), configLoader: ConfigLoader(paths: f.paths), agents: agents,
            terminals: f.terminals, accounts: f.accounts, paths: f.paths, hostID: ManagerFixture.host, now: { ManagerFixture.now }
        )
        await manager.installQueueHooks()
        let (snapshot, _) = try await agents.subscribe(r.agent)
        #expect(snapshot.conversation.queue?.items.map(\.text) == ["two", "three"])
        #expect(snapshot.conversation.queue?.paused == true)
        // Nothing is left to start a turn: the old supervisor's shutdown awaited its runner's last reports (and records
        // nothing once shutting down), and the new one has no runner until a prompt.
        #expect(f.fake.launches().count == 1)
        #expect(await !agents.isInTurn(r.agent))
        // A prompt resumes it: the oldest goes first.
        try f.fake.enqueue(["#await", FakeLine.initialize(), "#waitfile r9", FakeLine.text("two"), FakeLine.result("two")])
        try await manager.prompt(AgentPromptParams(agentID: r.agent, text: "four"))
        let queue = await agents.queue(of: r.agent, in: r.session)
        #expect(queue.items.map(\.text) == ["three", "four"])
        #expect(!queue.paused)
        #expect(await r.eventually { r.sentPrompts() == ["one", "two"] })
        await agents.stop([r.agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func aPromptDuringATurnUnpausesAPausedQueue() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        try f.fake.enqueue(Self.scenario())
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let item = QueuedPrompt(id: "q1", text: "later", queuedAt: ManagerFixture.now)
        await f.agents.mutateQueue(agent, in: session) { $0 = PromptQueue(items: [item], paused: true) }
        // A turn already running beside a paused queue (started past `prompt`).
        let project = try #require(await f.store.project(session.projectID))
        try await f.agents.startTurn("one", agent: agent, in: session, project: project)
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "newer"))
        let queue = await f.agents.queue(of: agent, in: session)
        #expect(queue.items.map(\.text) == ["later", "newer"])
        #expect(!queue.paused)
        // So the turn's successful end starts the oldest.
        try f.fake.touch("r1")
        #expect(await TerminalProbe.eventually {
            await f.agents.conversation(of: agent).items.contains { if case .user(let message) = $0 { message.text == "later" } else { false } }
        })
        await f.agents.stop([agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func sendNowWhileIdleIsRefusedInAMissingWorkspace() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let item = QueuedPrompt(id: "q1", text: "later", queuedAt: ManagerFixture.now)
        await f.agents.mutateQueue(agent, in: session) { $0 = PromptQueue(items: [item], paused: true) }
        try await f.store.updateSession(session.id) { $0.status = .missing }
        await expectError(.invalidRequest) { try await f.manager.queueSendNow(QueuedPromptTarget(agentID: agent, id: "q1")) }
        #expect(await f.agents.queue(of: agent, in: session) == PromptQueue(items: [item], paused: true))
        #expect(f.fake.launches().isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func theRequestHandlerRoutesTheQueueRequests() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let items = ["q1", "q2"].map { QueuedPrompt(id: $0, text: "text \($0)", queuedAt: ManagerFixture.now) }
        await f.agents.mutateQueue(agent, in: session) { $0 = PromptQueue(items: items, paused: true) }
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        #expect(await handler.handle(.agentQueueTake(QueuedPromptTarget(agentID: agent, id: "q1"))) == .queueTaken(QueueTaken(text: "text q1")))
        #expect(await handler.handle(.agentQueueCancel(QueuedPromptTarget(agentID: agent, id: "q2"))) == .accepted)
        guard case let .failure(error) = await handler.handle(.agentQueueSendNow(QueuedPromptTarget(agentID: agent, id: "q1"))) else {
            Issue.record("expected failure"); return
        }
        #expect(error.code == .notFound)
        #expect(await f.agents.queue(of: agent, in: session) == PromptQueue())
    }
}
