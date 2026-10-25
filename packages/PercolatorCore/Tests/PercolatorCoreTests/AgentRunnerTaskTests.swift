import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite struct AgentRunnerTaskTests {
    static let agent = AgentID(host: HostID(rawValue: "test"), local: "a1")
    static let stamp = Date(timeIntervalSince1970: 1_792_000_000)
    static let session = "00000000-0000-4000-8000-000000000001"

    struct Fixture {
        let temp: TempDir
        let fake: FakeClaude
        let hub = ConversationHub()
        let log = UpdateLog()
        let book = TaskBook(agent: AgentRunnerTaskTests.agent, log: nil, now: AgentRunnerTaskTests.stamp)
        let runner: AgentRunner

        init() throws {
            temp = try TempDir()
            fake = try FakeClaude.make(in: temp.url)
            runner = AgentRunner(agentID: AgentRunnerTaskTests.agent, hub: hub, now: { AgentRunnerTaskTests.stamp }, tasks: book, report: log.reporter)
        }

        func start(_ text: String = "go", idleTimeout: Duration = .seconds(60)) async throws {
            try await runner.startTurn(text, idleTimeout: idleTimeout, launch: { [fake, temp] in fake.configuration(workspace: temp.url) })
        }

        var tasks: [AgentTask] { hub.conversation(AgentRunnerTaskTests.agent).tasks }
    }

    @Test(.timeLimit(.minutes(1)))
    func taskEventsReachTheHubAsTaskUpdatesAndTheBook() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#await", FakeLine.initialize(sessionID: Self.session),
            FakeLine.taskStarted(id: "b1", toolUseID: "toolu_1", title: "Sleep"),
            FakeLine.backgroundBash(toolUseID: "toolu_1", taskID: "b1", outputFile: "/tmp/x/tasks/b1.output"),
            FakeLine.taskProgress(id: "b1", toolUseID: "toolu_1", tokens: 5, toolUses: 1, lastTool: "Bash"),
            FakeLine.result("started"),
        ])
        try await f.start()
        #expect(await TerminalProbe.eventually { f.tasks.first?.lastTool == "Bash" })
        #expect(f.tasks.map(\.id) == ["b1"])
        #expect(f.tasks[0].status == .running)
        #expect(f.book.entry(taskID: "b1")?.outputFile == "/tmp/x/tasks/b1.output")
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aListThatOmitsABackgroundTaskStopsItAndTheEventIsPublished() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#await", FakeLine.initialize(sessionID: Self.session),
            FakeLine.taskStarted(id: "b1", toolUseID: "toolu_1", title: "Sleep"),
            FakeLine.liveTasks([]),
            FakeLine.result("ok"),
        ])
        try await f.start()
        #expect(await TerminalProbe.eventually { f.tasks.first?.status == .stopped })
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aCrashStopsTheRunningTasksOfTheDeadProcess() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(["#await", FakeLine.initialize(sessionID: Self.session), FakeLine.taskStarted(id: "b1", toolUseID: "toolu_1", title: "Sleep"), "#exit 3"])
        try await f.start()
        #expect(await TerminalProbe.eventually { f.tasks.first?.status == .stopped })
        #expect(f.tasks[0].endedAt == Self.stamp)
        #expect(!f.book.hasRunning)
    }

    @Test(.timeLimit(.minutes(1)))
    func stoppingTheAgentStopsItsTasks() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(["#await", FakeLine.initialize(sessionID: Self.session), FakeLine.taskStarted(id: "b1", toolUseID: "toolu_1", title: "Sleep"), "#hang"])
        try await f.start()
        #expect(await TerminalProbe.eventually { f.tasks.first?.status == .running })
        await f.runner.stop()
        #expect(f.tasks.first?.status == .stopped)
    }

    @Test(.timeLimit(.minutes(1)))
    func aForegroundTaskWithoutATerminalEventIsStoppedAtTheTurnResultAndABackgroundOneIsNot() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#await", FakeLine.initialize(sessionID: Self.session),
            FakeLine.taskStarted(id: "s1", toolUseID: "toolu_s", title: "Explore", type: "local_agent", subagentType: "Explore"),
            FakeLine.taskStarted(id: "b1", toolUseID: "toolu_1", title: "Sleep"),
            FakeLine.result("done"),
            "#hang",
        ])
        try await f.start()
        #expect(await TerminalProbe.eventually { f.tasks.first { $0.id == "s1" }?.status == .stopped })
        #expect(f.tasks.first { $0.id == "s1" }?.endedAt == Self.stamp)
        #expect(f.tasks.first { $0.id == "b1" }?.status == .running)
        #expect(f.book.hasRunning)
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aForegroundTaskThatNeverEndsDoesNotKeepTheProcessFromRetiring() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#await", FakeLine.initialize(sessionID: Self.session),
            FakeLine.taskStarted(id: "s1", toolUseID: "toolu_s", title: "Explore", type: "local_agent"),
            FakeLine.result("done"),
            "#hang",
        ])
        try await f.start(idleTimeout: .milliseconds(100))
        #expect(await TerminalProbe.eventually(timeout: .seconds(15)) { await !f.runner.isProcessRunning })
        #expect(f.tasks.first?.status == .stopped)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRunningTaskKeepsTheProcessPastItsIdleTimeoutAndItsEndLetsTheProcessGo() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#await", FakeLine.initialize(sessionID: Self.session),
            FakeLine.taskStarted(id: "b1", toolUseID: "toolu_1", title: "Sleep"),
            FakeLine.result("started"),
            "#sleep 0.8",
            FakeLine.taskUpdated(id: "b1", status: "completed", endMs: 1_792_000_005_000),
        ])
        try await f.start(idleTimeout: .milliseconds(100))
        try await Task.sleep(for: .milliseconds(400))
        // Several idle timeouts have passed with the task running: the process is still there.
        #expect(await f.runner.isProcessRunning)
        #expect(f.tasks.first?.status == .running)
        // Once the task completed, the next idle timeout retires the process, and the task stays `completed` (not `stopped`).
        #expect(await TerminalProbe.eventually(timeout: .seconds(15)) { await !f.runner.isProcessRunning })
        #expect(f.tasks.first?.status == .completed)
        #expect(f.tasks[0].endedAt == Date(timeIntervalSince1970: 1_792_000_005))
    }

    @Test(.timeLimit(.minutes(1)))
    func stopTaskWritesTheControlRequestAndLeavesTheTaskRunningUntilClaudeSaysOtherwise() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#await", FakeLine.initialize(sessionID: Self.session),
            FakeLine.taskStarted(id: "b1", toolUseID: "toolu_1", title: "Sleep"),
            FakeLine.result("started"),
            "#await",
            "#sleep 0.3",
            FakeLine.taskUpdated(id: "b1", status: "killed", endMs: 1_792_000_005_000),
        ])
        try await f.start()
        #expect(await TerminalProbe.eventually { f.tasks.first?.status == .running })
        try await f.runner.stopTask("b1")
        let lines = try await f.fake.waitForStdin(count: 2)
        #expect(lines.last?.contains(#""subtype":"stop_task""#) == true)
        #expect(lines.last?.contains(#""task_id":"b1""#) == true)
        // Not optimistic: still running right after the request.
        #expect(f.tasks.first?.status == .running)
        #expect(await TerminalProbe.eventually { f.tasks.first?.status == .stopped })
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func stopTaskWithoutAProcessIsInvalid() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        await #expect(throws: ProtocolError.self) { try await f.runner.stopTask("b1") }
    }
}
