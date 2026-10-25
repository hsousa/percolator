import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `task.output` and `task.stop` through the request handler, over tasks seeded in the agent's task log (no Claude process).
@Suite struct TaskRequestTests {
    func handler(_ f: ManagerFixture) -> RequestHandler {
        RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, daemonVersion: "test")
    }

    func seed(_ f: ManagerFixture, _ session: Session, _ entries: [TaskBook.Entry]) throws {
        let log = TaskLog(directory: f.paths.projectDirectory(session.projectID).appending(path: "tasks", directoryHint: .isDirectory))
        try log.write(entries, for: session.agents[0].id)
    }

    func command(_ id: String, status: AgentTask.Status = .completed, file: String?) -> TaskBook.Entry {
        TaskBook.Entry(
            task: AgentTask(id: id, runID: "r", kind: .command, title: id, status: status, startedAt: ManagerFixture.now),
            outputFile: file, isBackground: true
        )
    }

    @Test(.timeLimit(.minutes(1)))
    func unknownAgentsAndTasksAreNotFound() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let ghost = AgentID(host: ManagerFixture.host, local: "nope")
        for request in [
            Request.taskOutput(TaskOutputParams(agentID: ghost, taskID: "t")), .taskStop(TaskStopParams(agentID: ghost, taskID: "t")),
            .taskOutput(TaskOutputParams(agentID: agent, taskID: "t")), .taskStop(TaskStopParams(agentID: agent, taskID: "t")),
        ] {
            guard case let .failure(error) = await handler(f).handle(request) else { Issue.record("expected a failure for \(request)"); continue }
            #expect(error.code == .notFound)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aSubagentHasNoOutputFile() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let subagent = TaskBook.Entry(
            task: AgentTask(id: "s1", runID: "r", kind: .subagent, title: "s1", status: .completed, startedAt: ManagerFixture.now),
            outputFile: nil, isBackground: false
        )
        try seed(f, session, [subagent])
        let response = await handler(f).handle(.taskOutput(TaskOutputParams(agentID: session.agents[0].id, taskID: "s1")))
        guard case let .failure(error) = response else { Issue.record("expected a failure"); return }
        #expect(error.code == .invalidRequest)
    }

    @Test(.timeLimit(.minutes(1)))
    func aFinishedCommandsOutputIsReadFromItsRecordedPathAndPagedByOffset() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let directory = f.temp.url.appending(path: "tasks", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appending(path: "c1.output")
        try Data("hello\n".utf8).write(to: path)
        try seed(f, session, [command("c1", file: path.path)])
        let agent = session.agents[0].id
        #expect(await handler(f).handle(.taskOutput(TaskOutputParams(agentID: agent, taskID: "c1")))
            == .taskOutput(TaskOutput(text: "hello\n", nextOffset: 6, running: false, truncated: false)))
        #expect(await handler(f).handle(.taskOutput(TaskOutputParams(agentID: agent, taskID: "c1", offset: 6)))
            == .taskOutput(TaskOutput(text: "", nextOffset: 6, running: false, truncated: false)))
    }

    @Test(.timeLimit(.minutes(1)))
    func aRecordedPathOutsideTheOutputShapeIsNeverRead() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try seed(f, session, [command("c1", file: "/etc/hosts"), command("c2", file: nil)])
        let agent = session.agents[0].id
        for id in ["c1", "c2"] {
            #expect(await handler(f).handle(.taskOutput(TaskOutputParams(agentID: agent, taskID: id)))
                == .taskOutput(TaskOutput(text: "", nextOffset: 0, running: false, truncated: false)))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func stoppingAFinishedTaskIsAcceptedAndStartsNothing() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try seed(f, session, [command("c1", file: nil)])
        #expect(await handler(f).handle(.taskStop(TaskStopParams(agentID: session.agents[0].id, taskID: "c1"))) == .accepted)
        #expect(f.fake.launches().isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func stoppingARunningTaskOfAnAgentWithoutAProcessIsInvalid() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let book = await f.agents.taskBookForTesting(agent, in: session)
        _ = book.apply(TaskSignal(kind: .started, taskID: "c1", runID: "r", title: "x", taskType: "local_bash", isBackgrounded: true), at: ManagerFixture.now)
        guard case let .failure(error) = await handler(f).handle(.taskStop(TaskStopParams(agentID: agent, taskID: "c1"))) else {
            Issue.record("expected a failure"); return
        }
        #expect(error.code == .invalidRequest)
        #expect(book.tasks[0].status == .running)
    }

    /// Archiving drops the agent's book; reloaded from its log, a task left running reads as stopped, so stopping it is a no-op.
    @Test(.timeLimit(.minutes(1)))
    func anArchivedAgentsOutputStaysReadableAndItsStopIsANoOp() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let directory = f.temp.url.appending(path: "tasks", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appending(path: "c1.output")
        try Data("kept\n".utf8).write(to: path)
        let agent = session.agents[0].id
        let book = await f.agents.taskBookForTesting(agent, in: session)
        _ = book.apply(TaskSignal(kind: .started, taskID: "c1", runID: "r", title: "x", taskType: "local_bash", isBackgrounded: true, outputFile: path.path), at: ManagerFixture.now)
        _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))
        #expect(await handler(f).handle(.taskOutput(TaskOutputParams(agentID: agent, taskID: "c1")))
            == .taskOutput(TaskOutput(text: "kept\n", nextOffset: 5, running: false, truncated: false)))
        #expect(await handler(f).handle(.taskStop(TaskStopParams(agentID: agent, taskID: "c1"))) == .accepted)
    }

    @Test(.timeLimit(.minutes(1)))
    func anOffsetPastTheEndThroughTheHandlerAnswersTheTail() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let directory = f.temp.url.appending(path: "tasks", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appending(path: "c1.output")
        try Data("abc".utf8).write(to: path)
        try seed(f, session, [command("c1", file: path.path)])
        #expect(await handler(f).handle(.taskOutput(TaskOutputParams(agentID: session.agents[0].id, taskID: "c1", offset: 99)))
            == .taskOutput(TaskOutput(text: "abc", nextOffset: 3, running: false, truncated: false)))
    }

    @Test(.timeLimit(.minutes(1)))
    func aRunningTasksOutputIsRunningAndItsStopReachesTheLiveProcess() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let directory = f.temp.url.appending(path: "tasks", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appending(path: "b1.output")
        try Data("working\n".utf8).write(to: path)
        try f.fake.enqueue([
            "#await", FakeLine.initialize(),
            FakeLine.taskStarted(id: "b1", toolUseID: "toolu_1", title: "Sleep"),
            FakeLine.backgroundBash(toolUseID: "toolu_1", taskID: "b1", outputFile: path.path),
            "#hang",
        ])
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "go"))
        let expected = Response.taskOutput(TaskOutput(text: "working\n", nextOffset: 8, running: true, truncated: false))
        let handler = handler(f)
        #expect(await TerminalProbe.eventually { await handler.handle(.taskOutput(TaskOutputParams(agentID: agent, taskID: "b1"))) == expected })
        #expect(await handler.handle(.taskStop(TaskStopParams(agentID: agent, taskID: "b1"))) == .accepted)
        let lines = try await f.fake.waitForStdin(count: 2)
        #expect(lines.last?.contains(#""subtype":"stop_task""#) == true)
        #expect(lines.last?.contains(#""task_id":"b1""#) == true)
        await f.agents.stop([agent])
    }
}
