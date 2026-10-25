import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Tasks across eviction, restart and forgetting (#136).
@Suite struct AgentSupervisorTaskTests {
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
}
