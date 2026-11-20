import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Tasks across eviction, restart and forgetting (#136).
@Suite(.timeLimit(.minutes(1))) struct AgentSupervisorTaskTests {
    private func log(_ f: ManagerFixture, _ session: Session) -> TaskLog {
        TaskLog(directory: f.paths.projectDirectory(session.projectID).appending(path: "tasks", directoryHint: .isDirectory))
    }

    @Test(.timeLimit(.minutes(1)))
    func tasksSurviveEvictionAndAreInTheRebuiltSnapshot() async throws {
        let f = try await ManagerFixture.make(recordTurns: true, conversationIdleTimeout: .milliseconds(1))
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue([
            "#await", FakeLine.initialize(),
            FakeLine.taskStarted(id: "b1", toolUseID: "toolu_1", title: "Sleep"),
            FakeLine.taskUpdated(id: "b1", status: "completed", endMs: 1_792_000_005_000),
            FakeLine.result("ok"),
        ])
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "go"))
        #expect(await TerminalProbe.eventually { await f.agents.conversation(of: agent).tasks.map(\.status) == [.completed] })
        await f.agents.stop([agent])
        try await Task.sleep(for: .milliseconds(20))
        #expect(await f.agents.evictIdleConversations() == [agent])
        #expect(await f.agents.conversation(of: agent).tasks.isEmpty)

        let (snapshot, _) = try await f.agents.subscribe(agent)
        #expect(snapshot.conversation.tasks.map(\.id) == ["b1"])
        #expect(snapshot.conversation.tasks[0].status == .completed)
    }

    @Test(.timeLimit(.minutes(1)))
    func evictingAnAgentWithoutAProcessDropsItsBookAndRunnerAndALaterReadReloadsTheTasksFromTheLog() async throws {
        let f = try await ManagerFixture.make(recordTurns: true, conversationIdleTimeout: .milliseconds(1))
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue([
            "#await", FakeLine.initialize(),
            FakeLine.taskStarted(id: "b1", toolUseID: "toolu_1", title: "Sleep"),
            FakeLine.taskUpdated(id: "b1", status: "completed", endMs: 1_792_000_005_000),
            FakeLine.result("ok"),
        ])
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "go"))
        #expect(await TerminalProbe.eventually { await f.agents.conversation(of: agent).tasks.map(\.status) == [.completed] })
        await f.agents.stop([agent])
        #expect(await f.agents.bookCountForTesting == 1)
        try await Task.sleep(for: .milliseconds(20))
        #expect(await f.agents.evictIdleConversations() == [agent])
        #expect(await f.agents.bookCountForTesting == 0)
        #expect(await f.agents.runnerCountForTesting == 0)

        let (snapshot, _) = try await f.agents.subscribe(agent)
        #expect(snapshot.conversation.tasks.map(\.id) == ["b1"])
        #expect(snapshot.conversation.tasks[0].status == .completed)
    }

    @Test(.timeLimit(.minutes(1)))
    func aTaskLeftRunningOnDiskIsStoppedWhenTheAgentIsLoadedAfterARestart() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let running = AgentTask(id: "b1", runID: "r1", kind: .command, title: "Sleep", startedAt: ManagerFixture.now)
        try log(f, session).write([TaskBook.Entry(task: running, outputFile: "/tmp/x/tasks/b1.output", isBackground: true)], for: agent)

        let (snapshot, _) = try await f.agents.subscribe(agent)
        #expect(snapshot.conversation.tasks.map(\.status) == [.stopped])
        #expect(snapshot.conversation.tasks[0].endedAt == ManagerFixture.now)
        #expect(log(f, session).read(agent).first?.task.status == .stopped)
        #expect(log(f, session).read(agent).first?.outputFile == "/tmp/x/tasks/b1.output")
    }

    @Test(.timeLimit(.minutes(1)))
    func aProcessThatExitsWithARunningTaskLeavesItStoppedOnDiskAndAfterEviction() async throws {
        let f = try await ManagerFixture.make(recordTurns: true, conversationIdleTimeout: .milliseconds(1))
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue([
            "#await", FakeLine.initialize(),
            FakeLine.taskStarted(id: "b1", toolUseID: "toolu_1", title: "Sleep"),
            "#exit 3",
        ])
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "go"))
        #expect(await TerminalProbe.eventually { await f.agents.conversation(of: agent).tasks.map(\.status) == [.stopped] })
        #expect(await TerminalProbe.eventually { log(f, session).read(agent).map(\.task.status) == [.stopped] })
        try await Task.sleep(for: .milliseconds(20))
        #expect(await f.agents.evictIdleConversations() == [agent])
        let (snapshot, _) = try await f.agents.subscribe(agent)
        #expect(snapshot.conversation.tasks.map(\.status) == [.stopped])
    }

    @Test(.timeLimit(.minutes(1)))
    func stoppingAnAgentWithARunningTaskStopsItAndTheLogReloadsItStopped() async throws {
        let f = try await ManagerFixture.make(recordTurns: true, conversationIdleTimeout: .milliseconds(1))
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.taskStarted(id: "b1", toolUseID: "toolu_1", title: "Sleep"), "#hang"])
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "go"))
        #expect(await TerminalProbe.eventually { await f.agents.conversation(of: agent).tasks.map(\.status) == [.running] })
        await f.agents.stop([agent])
        #expect(await f.agents.conversation(of: agent).tasks.map(\.status) == [.stopped])
        #expect(log(f, session).read(agent).map(\.task.status) == [.stopped])
        try await Task.sleep(for: .milliseconds(20))
        #expect(await f.agents.evictIdleConversations() == [agent])
        await f.agents.forget([agent])
        let (snapshot, _) = try await f.agents.subscribe(agent)
        #expect(snapshot.conversation.tasks.map(\.status) == [.stopped])
    }

    @Test(.timeLimit(.minutes(1)))
    func aCorruptTaskLogLoadsAsNoTasks() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let log = log(f, session)
        try FileManager.default.createDirectory(at: log.directory, withIntermediateDirectories: true)
        try Data("{{{".utf8).write(to: try #require(log.url(for: agent)))
        let (snapshot, _) = try await f.agents.subscribe(agent)
        #expect(snapshot.conversation.tasks.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func forgettingAnAgentDropsItsBook() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let first = await f.agents.taskBookForTesting(agent, in: session)
        #expect(await f.agents.taskBookForTesting(agent, in: session) === first)
        await f.agents.forget([agent])
        #expect(await f.agents.taskBookForTesting(agent, in: session) !== first)
    }

    // MARK: Running count on the session's agent (#137)

    @Test(.timeLimit(.minutes(1)))
    func theSessionCarriesItsAgentsRunningCount() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue([
            "#await", FakeLine.initialize(),
            FakeLine.taskStarted(id: "b1", toolUseID: "toolu_1", title: "Sleep"),
            FakeLine.result("started"),
            // Held running until the test has seen it: no timing window under load.
            "#waitfile finish",
            FakeLine.taskUpdated(id: "b1", status: "completed", endMs: 1_792_000_005_000),
            "#hang",
        ])
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "go"))
        #expect(await TerminalProbe.eventually {
            let stored = await f.store.session(session.id)
            return stored?.status == .idle && stored?.agents[0].runningTasks == 1
        })
        let idle = try #require(await f.store.session(session.id))
        try f.fake.touch("finish")
        #expect(await TerminalProbe.eventually { await f.store.session(session.id)?.agents[0].runningTasks == nil })
        // The count never touches the session's lifecycle fields.
        let after = try #require(await f.store.session(session.id))
        #expect(after.status == idle.status)
        #expect(after.unread == idle.unread)
        #expect(after.lastActivityAt == idle.lastActivityAt)
        await f.agents.stop([agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func aCountChangePublishesTheSessionOnceAndProgressDoesNot() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue([
            "#await", FakeLine.initialize(),
            FakeLine.taskStarted(id: "b1", toolUseID: "toolu_1", title: "Sleep"),
            FakeLine.result("started"),
            "#sleep 0.3",
            FakeLine.taskProgress(id: "b1", toolUseID: "toolu_1", tokens: 5, toolUses: 1, lastTool: "Bash"),
            "#sleep 0.3",
            FakeLine.taskUpdated(id: "b1", status: "completed", endMs: 1_792_000_005_000),
            "#hang",
        ])
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "go"))
        // Up to the turn's end, which already carries the count of the task it left running.
        var ended: Session?
        var started = false
        while ended == nil, let event = await events.next() {
            guard case let .sessionUpserted(upserted) = event.event, upserted.id == session.id else { continue }
            if upserted.status == .running { started = true } else if started, upserted.status == .idle { ended = upserted }
        }
        guard let ended, ended.agents[0].runningTasks == 1 else {
            Issue.record("the turn ended without the running count: \(String(describing: ended?.agents[0].runningTasks))"); return
        }
        // Then exactly one upsert: the task's end. The progress in between published none.
        var later: [Session] = []
        while let event = await events.next() {
            guard case let .sessionUpserted(upserted) = event.event, upserted.id == session.id else { continue }
            later.append(upserted)
            if upserted.agents[0].runningTasks == nil { break }
        }
        #expect(later.count == 1)
        #expect(later.first?.status == .idle)
        #expect(later.first?.unread == ended.unread)
        #expect(later.first?.lastActivityAt == ended.lastActivityAt)
        #expect(await f.agents.conversation(of: agent).tasks.first?.lastTool == "Bash")
        await f.agents.stop([agent])
    }

    @Test func restoreRunningTasksClearsStoredCountsAndLeavesArchivedSessionsAlone() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let live = try await f.rootSession(named: "live")
        let archived = try await f.manager.createSession(SessionCreateParams(projectID: live.projectID, name: "archived", workspace: .root)).session
        try await f.store.updateSession(live.id) { $0.agents[0].runningTasks = 2 }
        try await f.store.updateSession(archived.id) {
            $0.agents[0].runningTasks = 1
            $0.status = .archived
        }

        await f.agents.restoreRunningTasks()
        #expect(await f.store.session(live.id)?.agents[0].runningTasks == nil)
        #expect(await f.store.session(archived.id)?.agents[0].runningTasks == 1)
        // Persisted: what a restart reads.
        await f.store.flush()
        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        _ = try await reloaded.load()
        #expect(await reloaded.session(live.id)?.agents[0].runningTasks == nil)
        #expect(await reloaded.session(archived.id)?.agents[0].runningTasks == 1)
    }

    @Test func archivingClearsTheStoredCount() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await f.store.updateSession(session.id) { $0.agents[0].runningTasks = 2 }

        let archived = try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))
        #expect(archived.status == .archived)
        #expect(archived.agents[0].runningTasks == nil)
    }

    /// #836: a background task outliving its turn (a build, a test run) refuses an `ifIdle` archive `workRunning`;
    /// `stopWork` archives.
    @Test func runningTasksRefuseAnIfIdleArchive() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await f.store.updateSession(session.id) { $0.agents[0].runningTasks = 1 }

        let ifIdle = SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false, ifIdle: true)
        await #expect { try await f.manager.archiveSession(ifIdle) } throws: { ($0 as? ProtocolError)?.code == .workRunning }
        #expect(await f.store.session(session.id)?.status != .archived)

        let stop = SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false, ifIdle: true, stopWork: true)
        #expect(try await f.manager.archiveSession(stop).status == .archived)
    }

    @Test func anArchivedSessionIsNotUpdated() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await f.store.updateSession(session.id) { $0.status = .archived }
        await f.agents.recordForTesting(.runningTasks(1), agent: session.agents[0].id, session: session.id)
        #expect(await f.store.session(session.id)?.agents[0].runningTasks == nil)
    }

    @Test func aRecordedCountIsStoredAndZeroClearsIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        await f.agents.recordForTesting(.runningTasks(3), agent: agent, session: session.id)
        #expect(await f.store.session(session.id)?.agents[0].runningTasks == 3)
        await f.agents.recordForTesting(.runningTasks(0), agent: agent, session: session.id)
        #expect(await f.store.session(session.id)?.agents[0].runningTasks == nil)
    }
}
