import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct AgentRunnerTaskTests {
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
    func commandCallsAreStampedOnceWithTheProcessThatRanThem() async throws {
        // #1101: the slot matcher's input: each Bash call once (a repeated block keeps its first stamp), no other tool.
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#await", FakeLine.initialize(sessionID: Self.session),
            FakeLine.toolUse(id: "toolu_1", command: "scripts/test.sh"),
            FakeLine.toolUse(id: "toolu_1", command: "scripts/test.sh"),
            FakeLine.toolResult(toolUseID: "toolu_1", content: "done"),
            FakeLine.toolUse(id: "toolu_2", name: "Read", input: #"{"file_path":"/x"}"#),
            FakeLine.toolUse(id: "toolu_3", command: "swift build", messageID: "msg_2"),
            FakeLine.result("ok"),
            "#await",
        ])
        try await f.start()
        #expect(await TerminalProbe.eventually { await f.runner.commandCalls()?.calls.count == 2 })
        let calls = try #require(await f.runner.commandCalls())
        #expect(calls.calls.map(\.toolUseID) == ["toolu_1", "toolu_3"])
        #expect(calls.calls.map(\.seenAt) == [Self.stamp, Self.stamp])
        // #1669: each call's message and whether its result came.
        #expect(calls.calls.last?.messageID == "msg_2" && calls.calls.first?.messageID != "msg_2")
        #expect(calls.calls.map(\.endedAt) == [Self.stamp, nil])
        #expect(calls.processID == (await f.runner.processID))
        await f.runner.stop()
        #expect(await f.runner.commandCalls() == nil, "no process, no calls")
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
        #expect(await TerminalProbe.eventually { await !f.runner.isProcessRunning })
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
            "#waitfile finish",
            FakeLine.taskUpdated(id: "b1", status: "completed", endMs: 1_792_000_005_000),
        ])
        try await f.start(idleTimeout: .milliseconds(100))
        // From the task's start (a loaded machine can take a while to get the fake that far), not from the prompt.
        #expect(await TerminalProbe.eventually { f.tasks.first?.status == .running })
        try await Task.sleep(for: .milliseconds(300))
        // Several idle timeouts have passed with the task running: the process is still there.
        #expect(await f.runner.isProcessRunning)
        #expect(f.tasks.first?.status == .running)
        // The fake holds the task open until now, so the pause above can't outlast it.
        try f.fake.touch("finish")
        // Once the task completed, the next idle timeout retires the process, and the task stays `completed` (not `stopped`).
        #expect(await TerminalProbe.eventually { await !f.runner.isProcessRunning })
        #expect(f.tasks.first?.status == .completed)
        #expect(f.tasks[0].endedAt == Date(timeIntervalSince1970: 1_792_000_005))
    }

    /// #616: a foreground command Claude moved to the background on its timeout outlives the turn, and the process stays
    /// for it (retiring the process killed the command and its notification).
    @Test(.timeLimit(.minutes(1)))
    func aCommandMovedToTheBackgroundKeepsTheProcessPastTheTurnUntilItEnds() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#await", FakeLine.initialize(sessionID: Self.session),
            FakeLine.taskStarted(id: "b1", toolUseID: "toolu_1", title: "Run tests", background: false),
            FakeLine.movedToBackground(toolUseID: "toolu_1", taskID: "b1", outputFile: "/tmp/x/tasks/b1.output"),
            FakeLine.result("waiting"),
            "#waitfile finish",
            FakeLine.taskUpdated(id: "b1", status: "killed", endMs: 1_792_000_005_000),
        ])
        try await f.start(idleTimeout: .milliseconds(100))
        #expect(await TerminalProbe.eventually { await !f.runner.isInTurn })
        #expect(f.book.entry(taskID: "b1")?.isBackground == true)
        try await Task.sleep(for: .milliseconds(300))
        // Several idle timeouts have passed since the turn ended: the command still runs and so does the process.
        #expect(f.tasks.first?.status == .running)
        #expect(await f.runner.isProcessRunning)
        try f.fake.touch("finish")
        #expect(await TerminalProbe.eventually { await !f.runner.isProcessRunning })
        #expect(f.tasks.first?.status == .stopped)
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
            // Held until the test has checked the task is still running (a pause could end first on a loaded machine).
            "#waitfile killed",
            FakeLine.taskUpdated(id: "b1", status: "killed", endMs: 1_792_000_005_000),
        ])
        try await f.start()
        #expect(await TerminalProbe.eventually { f.tasks.first?.status == .running })
        try await f.runner.stopTask("b1")
        let stop = try await f.fake.waitForStdinLine(containing: #""subtype":"stop_task""#)
        #expect(stop?.contains(#""task_id":"b1""#) == true)
        // Not optimistic: still running right after the request.
        #expect(f.tasks.first?.status == .running)
        try f.fake.touch("killed")
        #expect(await TerminalProbe.eventually { f.tasks.first?.status == .stopped })
        await f.runner.stop()
    }

    // MARK: Running count (#137)

    private static func counts(_ updates: [AgentRunnerUpdate]) -> [Int] {
        updates.compactMap { if case let .runningTasks(count) = $0 { count } else { nil } }
    }

    @Test(.timeLimit(.minutes(1)))
    func theRunningCountIsReportedWhenItChanges() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#await", FakeLine.initialize(sessionID: Self.session),
            FakeLine.taskStarted(id: "b1", toolUseID: "toolu_1", title: "Sleep"),
            FakeLine.taskStarted(id: "b2", toolUseID: "toolu_2", title: "Sleep more"),
            FakeLine.taskUpdated(id: "b1", status: "completed", endMs: 1_792_000_005_000),
            FakeLine.result("ok"),
            "#hang",
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start()
        let seen = await updates.collect { $0.endsTurn }
        #expect(Self.counts(seen) == [1, 2, 1])
        #expect(!AgentRunnerUpdate.runningTasks(1).isStatus)
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func progressAloneReportsNoCount() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#await", FakeLine.initialize(sessionID: Self.session),
            FakeLine.taskStarted(id: "b1", toolUseID: "toolu_1", title: "Sleep"),
            FakeLine.taskProgress(id: "b1", toolUseID: "toolu_1", tokens: 5, toolUses: 1, lastTool: "Bash"),
            FakeLine.taskProgress(id: "b1", toolUseID: "toolu_1", tokens: 9, toolUses: 2, lastTool: "Read"),
            FakeLine.result("ok"),
            "#hang",
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start()
        let seen = await updates.collect { $0.endsTurn }
        #expect(f.tasks.first?.lastTool == "Read")
        #expect(Self.counts(seen) == [1])
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aCrashReportsZero() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(["#await", FakeLine.initialize(sessionID: Self.session), FakeLine.taskStarted(id: "b1", toolUseID: "toolu_1", title: "Sleep"), "#exit 3"])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start()
        let seen = await updates.collect { if case .exited = $0 { true } else { false } }
        #expect(Self.counts(seen) == [1, 0])
        // The zero is reported with the task stop, before the exit.
        let zero = try #require(seen.firstIndex(of: .runningTasks(0)))
        let exit = try #require(seen.firstIndex { if case .exited = $0 { true } else { false } })
        #expect(zero < exit)
    }

    @Test(.timeLimit(.minutes(1)))
    func aListOmittingABackgroundTaskReportsTheLowerCount() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#await", FakeLine.initialize(sessionID: Self.session),
            FakeLine.taskStarted(id: "b1", toolUseID: "toolu_1", title: "Sleep"),
            FakeLine.liveTasks([]),
            FakeLine.result("ok"),
            "#hang",
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start()
        let seen = await updates.collect { $0.endsTurn }
        #expect(Self.counts(seen) == [1, 0])
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func stopTaskWithoutAProcessIsInvalid() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        await #expect(throws: ProtocolError.self) { try await f.runner.stopTask("b1") }
    }
}
