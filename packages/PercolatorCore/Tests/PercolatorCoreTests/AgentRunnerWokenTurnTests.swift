import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Turns a background task wakes the idle agent for (#484): Claude starts one per task notification (`init` … a `result`
/// whose `origin.kind` is "task-notification"). One for task progress is quiet (`.quietTurnStarted` … `.quietTurnEnded`); one
/// after a background task stopped is a turn like the person's from its start; one in which one stops, that errs, or of any
/// other origin ends as one (`.turnEnded`).
@Suite(.timeLimit(.minutes(1))) struct AgentRunnerWokenTurnTests {
    static let agent = AgentID(host: HostID(rawValue: "test"), local: "a1")
    static let session = "00000000-0000-4000-8000-000000000001"

    struct Fixture {
        let temp: TempDir
        let fake: FakeClaude
        let hub = ConversationHub()
        let log: UpdateLog
        let book = TaskBook(agent: AgentRunnerWokenTurnTests.agent, log: nil, now: Date(timeIntervalSince1970: 1_792_000_000))
        let runner: AgentRunner

        init(includeStatus: Bool = false) throws {
            log = UpdateLog(includeStatus: includeStatus)
            temp = try TempDir()
            fake = try FakeClaude.make(in: temp.url)
            runner = AgentRunner(agentID: AgentRunnerWokenTurnTests.agent, hub: hub, tasks: book, report: log.reporter)
        }

        func start(_ text: String = "go") async throws {
            try await runner.startTurn(text, idleTimeout: .seconds(60), launch: { [fake, temp] in fake.configuration(workspace: temp.url) })
        }
    }

    static func isTurnState(_ update: AgentRunnerUpdate) -> Bool {
        switch update {
        case .turnStarted, .turnEnded, .quietTurnStarted, .quietTurnEnded, .waitingForUser, .resumed: true
        default: false
        }
    }

    /// The person's turn, which starts background command `m1`.
    static let person = [
        "#await", FakeLine.initialize(sessionID: session), FakeLine.taskStarted(id: "m1", toolUseID: "toolu_m", title: "Monitor"),
        FakeLine.text("started"), FakeLine.result("started")
    ]

    /// The person's turn, then the idle agent woken by `m1`'s progress (`init` while idle).
    static func personThenWoken(_ woken: [String]) -> [String] {
        person + [FakeLine.initialize(sessionID: session)] + woken
    }

    @Test(.timeLimit(.minutes(1)))
    func aRecordedMonitorAlertsOnlyForThePersonsTurnAndTheMonitorsEnd() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let recorded = try ClaudeFixtures.lines("monitor-wakes").map { String(decoding: $0, as: UTF8.self) }
        try f.fake.enqueue(["#await"] + recorded)
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start()
        var turns: [AgentRunnerUpdate] = []
        while turns.count(where: { $0 == .turnEnded(succeeded: true) }) < 2, let update = await updates.next() {
            if Self.isTurnState(update) { turns.append(update) }
        }
        #expect(turns == [
            .turnStarted, .turnEnded(succeeded: true),
            .quietTurnStarted, .quietTurnEnded, .quietTurnStarted, .quietTurnEnded, .quietTurnStarted, .quietTurnEnded,
            .turnStarted, .turnEnded(succeeded: true),
        ])
        await f.runner.stop()
    }

    /// #616: a foreground command Claude moved to the background on its timeout still runs after the turn ends (so the idle
    /// process isn't retired under it), and its completion wakes the agent with news.
    @Test(.timeLimit(.minutes(1)))
    func aRecordedCommandMovedToTheBackgroundOnItsTimeoutOutlivesTheTurnAndWakesTheAgent() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        var recorded = try ClaudeFixtures.lines("background-timeout").map { String(decoding: $0, as: UTF8.self) }
        let firstResult = try #require(recorded.firstIndex { $0.contains(#""type":"result""#) })
        recorded.insert("#waitfile go", at: firstResult + 1)
        try f.fake.enqueue(["#await"] + recorded)
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start()
        var turns: [AgentRunnerUpdate] = []
        while turns.isEmpty || turns.last != .turnEnded(succeeded: true), let update = await updates.next() {
            if Self.isTurnState(update) { turns.append(update) }
        }
        // The person's turn ended with the command still going: what keeps the idle process from retiring.
        #expect(f.book.hasRunning)
        #expect(f.book.tasks.map(\.status) == [.running])
        #expect(await !f.runner.isInTurn)
        try f.fake.touch("go")
        // A woken turn that ends quiet counts too, so the bug fails on the comparison below instead of the time limit.
        while turns.count(where: { $0 == .turnEnded(succeeded: true) || $0 == .quietTurnEnded }) < 2, let update = await updates.next() {
            if Self.isTurnState(update) { turns.append(update) }
        }
        #expect(turns == [.turnStarted, .turnEnded(succeeded: true), .turnStarted, .turnEnded(succeeded: true)])
        #expect(f.book.tasks.map(\.status) == [.completed])
        await f.runner.stop()
    }

    /// #747: a sub-agent the Agent tool runs in the background is a background task (as a background command or a Monitor is),
    /// so the turn that starts it ends with it running. Its end wakes the agent twice: the hand-back (origin "peer") is the
    /// news, the task notification after it is quiet.
    @Test(.timeLimit(.minutes(1)))
    func aRecordedBackgroundSubagentOutlivesItsTurnAndItsHandBackIsTheNews() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        var recorded = try ClaudeFixtures.lines("background-subagent").map { String(decoding: $0, as: UTF8.self) }
        let firstResult = try #require(recorded.firstIndex { $0.contains(#""type":"result""#) })
        recorded.insert("#waitfile go", at: firstResult + 1)
        try f.fake.enqueue(["#await"] + recorded)
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start()
        var turns: [AgentRunnerUpdate] = []
        while turns.last != .turnEnded(succeeded: true), let update = await updates.next() {
            if Self.isTurnState(update) { turns.append(update) }
        }
        #expect(f.book.runningBackgroundKeys.count == 1)
        #expect(f.book.tasks.map(\.kind) == [.subagent])
        try f.fake.touch("go")
        while turns.count < 6, let update = await updates.next() {
            if Self.isTurnState(update) { turns.append(update) }
        }
        #expect(turns == [
            .turnStarted, .turnEnded(succeeded: true), .turnStarted, .turnEnded(succeeded: true), .quietTurnStarted, .quietTurnEnded,
        ])
        #expect(f.book.runningBackgroundKeys.isEmpty)
        await f.runner.stop()
    }

    /// #757: a resumed process reports a background command the last one left running as a task notification and runs it
    /// as a turn of its own (`init`, a `result` with task-notification origin) before the prompt it was sent. That result
    /// isn't the prompt's: the turn goes on until the prompt's own (here `/compact`'s, after its boundary).
    @Test(.timeLimit(.minutes(1)))
    func aRecordedNotificationARelaunchRunsAheadOfThePromptDoesNotEndItsTurn() async throws {
        let f = try Fixture(includeStatus: true)
        defer { f.temp.remove() }
        let recorded = try ClaudeFixtures.lines("orphan-relaunch-compact").map { String(decoding: $0, as: UTF8.self) }
        try f.fake.enqueue(["#await"] + recorded)
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("/compact")
        let turn = await updates.collect { $0 == .turnEnded(succeeded: true) }
        #expect(turn.filter(Self.isTurnState) == [.turnStarted, .turnEnded(succeeded: true)])
        #expect(turn.contains(.contextUsage(8807)), "the turn ends after the compaction, not at the notification's result")
        #expect(await !f.runner.isInTurn)
        await f.runner.stop()
    }

    /// The process exiting between the notification's result and the prompt's ends the turn as the crash it is.
    @Test(.timeLimit(.minutes(1)))
    func aCrashAfterANotificationAheadOfThePromptIsACrash() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let recorded = try ClaudeFixtures.lines("orphan-relaunch-compact").map { String(decoding: $0, as: UTF8.self) }
        let firstResult = try #require(recorded.firstIndex { $0.contains(#""type":"result""#) })
        try f.fake.enqueue(["#await"] + recorded[...firstResult] + ["#exit 3"])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start()
        let rest = await updates.collect { if case .exited = $0 { true } else { false } }
        #expect(rest.filter(Self.isTurnState) == [.turnStarted])
        guard case let .exited(info?)? = rest.last else { Issue.record("expected a crash exit, got \(String(describing: rest.last))"); return }
        #expect(info.reason == .crashed)
    }

    /// A prompt can reach the runner after the caller saw it idle and a woken turn began: it waits for that turn, then runs.
    @Test(.timeLimit(.minutes(1)))
    func aPromptDuringAWokenTurnWaitsForItThenRuns() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(Self.personThenWoken([
            FakeLine.text("tick", messageID: "msg_2"), "#waitfile go", FakeLine.wokenResult("tick"),
            "#await", FakeLine.text("next", messageID: "msg_3"), FakeLine.result("next"),
        ]))
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start()
        _ = await updates.collect { $0 == .turnEnded(succeeded: true) }
        #expect(await TerminalProbe.eventually { await f.runner.isInTurn })
        async let next: Void = f.start("next")
        #expect(await TerminalProbe.eventually { await f.runner.promptsWaitingForWokenTurn == 1 })
        try f.fake.touch("go")
        try await next
        let turns = await updates.collect { $0 == .turnEnded(succeeded: true) }.filter(Self.isTurnState)
        #expect(turns == [.quietTurnStarted, .quietTurnEnded, .turnStarted, .turnEnded(succeeded: true)])
        await f.runner.stop()
    }

    /// The woken turn asks the person for something while a prompt waits for it: that prompt is busy, like during any turn.
    @Test(.timeLimit(.minutes(1)))
    func aPromptWaitingForAWokenTurnIsBusyOnceItWaitsOnThePerson() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(Self.personThenWoken([
            FakeLine.toolUse(id: "t1", command: "ls", messageID: "msg_2"), "#waitfile go",
            FakeLine.permission(requestID: "r1", toolUseID: "t1", command: "ls"), "#hang",
        ]))
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start()
        _ = await updates.collect { $0 == .turnEnded(succeeded: true) }
        #expect(await TerminalProbe.eventually { await f.runner.isInTurn })
        async let next: Void = f.start("next")
        #expect(await TerminalProbe.eventually { await f.runner.promptsWaitingForWokenTurn == 1 })
        try f.fake.touch("go")
        do {
            try await next
            Issue.record("expected the waiting prompt to be busy")
        } catch let error as ProtocolError {
            #expect(error.code == .sessionBusy)
        }
        await f.runner.stop()
    }

    /// The person stopping a quiet turn (an interrupt, Send now) makes its error result theirs: still quiet.
    @Test(.timeLimit(.minutes(1)))
    func interruptingAQuietTurnKeepsItQuiet() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(Self.personThenWoken([
            FakeLine.text("tick", messageID: "msg_2"), "#await", FakeLine.wokenResult("interrupted", isError: true),
        ]))
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start()
        _ = await updates.collect { $0 == .turnEnded(succeeded: true) }
        _ = await updates.collect { $0 == .quietTurnStarted }
        await f.runner.interrupt()
        let rest = await updates.collect { $0 == .quietTurnEnded || $0.endsTurn }.filter(Self.isTurnState)
        #expect(rest == [.quietTurnEnded])
        await f.runner.stop()
    }

    /// A foreground subagent the quiet turn runs and waits on ending is part of that turn, not news.
    @Test(.timeLimit(.minutes(1)))
    func aForegroundTaskEndingInAQuietTurnKeepsItQuiet() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(Self.personThenWoken([
            FakeLine.taskStarted(id: "s1", toolUseID: "toolu_s", title: "Look", type: "local_agent"),
            FakeLine.taskUpdated(id: "s1", status: "completed", endMs: 1_792_000_000_000),
            FakeLine.taskNotification(id: "s1", toolUseID: "toolu_s", status: "completed", outputFile: nil),
            FakeLine.wokenResult("looked"),
        ]))
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start()
        _ = await updates.collect { $0 == .turnEnded(succeeded: true) }
        let woken = await updates.collect { $0 == .quietTurnEnded || $0.endsTurn }.filter(Self.isTurnState)
        #expect(woken == [.quietTurnStarted, .quietTurnEnded])
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aTaskTheAgentStopsInAWokenTurnAlerts() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(Self.personThenWoken([
            FakeLine.taskUpdated(id: "m1", status: "killed", endMs: 1_792_000_000_000), FakeLine.wokenResult("stopped it"),
        ]))
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start()
        _ = await updates.collect { $0 == .turnEnded(succeeded: true) }
        let woken = await updates.collect { $0 == .turnEnded(succeeded: true) || $0 == .quietTurnEnded }.filter(Self.isTurnState)
        #expect(woken == [.quietTurnStarted, .turnEnded(succeeded: true)])
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aWokenTurnThatFailsAlerts() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(Self.personThenWoken([FakeLine.wokenResult("API Error", isError: true)]))
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start()
        _ = await updates.collect { $0 == .turnEnded(succeeded: true) }
        let woken = await updates.collect { $0 == .turnEnded(succeeded: false) || $0 == .quietTurnEnded }.filter(Self.isTurnState)
        #expect(woken == [.quietTurnStarted, .turnEnded(succeeded: false)])
        await f.runner.stop()
    }

    /// A turn the idle agent started for anything but a task notification (no `origin`) is news.
    @Test(.timeLimit(.minutes(1)))
    func aTurnOfAnotherOriginAlerts() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(Self.personThenWoken([FakeLine.text("hello", messageID: "msg_2"), FakeLine.result("hello")]))
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start()
        _ = await updates.collect { $0 == .turnEnded(succeeded: true) }
        let woken = await updates.collect { $0 == .turnEnded(succeeded: true) || $0 == .quietTurnEnded }.filter(Self.isTurnState)
        #expect(woken == [.quietTurnStarted, .turnEnded(succeeded: true)])
        await f.runner.stop()
    }

    /// A task that ended while the agent was idle makes the turn it wakes for a visible one from its start.
    @Test(.timeLimit(.minutes(1)))
    func aTaskEndedWhileIdleMakesTheTurnItWakesForVisible() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(Self.person + [
            FakeLine.taskNotification(id: "m1", toolUseID: "toolu_1", status: "completed", outputFile: nil),
            FakeLine.initialize(sessionID: Self.session), "#waitfile go", FakeLine.wokenResult("done"),
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start()
        _ = await updates.collect { $0 == .turnEnded(succeeded: true) }
        // Started at its `init`, before its result.
        #expect(await updates.collect { Self.isTurnState($0) }.filter(Self.isTurnState) == [.turnStarted])
        try f.fake.touch("go")
        #expect(await updates.collect { Self.isTurnState($0) }.filter(Self.isTurnState) == [.turnEnded(succeeded: true)])
        await f.runner.stop()
    }

    /// A quiet turn that asks for something still says so (`waitingForUser` is the person's notification); its end stays quiet.
    @Test(.timeLimit(.minutes(1)))
    func aPermissionRequestInAQuietTurnStillWaitsForThePerson() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(Self.personThenWoken([
            FakeLine.toolUse(id: "t1", command: "ls", messageID: "msg_2"), FakeLine.permission(requestID: "r1", toolUseID: "t1", command: "ls"),
            "#await", FakeLine.toolResult(toolUseID: "t1", content: "a"), FakeLine.wokenResult("tick"),
        ]))
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start()
        _ = await updates.collect { $0 == .turnEnded(succeeded: true) }
        #expect(await updates.collect { $0 == .waitingForUser }.filter(Self.isTurnState) == [.quietTurnStarted, .waitingForUser])
        try await f.runner.respond(to: "r1", with: .allow)
        let rest = await updates.collect { $0 == .quietTurnEnded || $0 == .turnEnded(succeeded: true) }.filter(Self.isTurnState)
        #expect(rest == [.resumed, .quietTurnEnded])
        await f.runner.stop()
    }

    /// A crash during a quiet turn is still a crash (the turn was the runner's): an exit is reported.
    @Test(.timeLimit(.minutes(1)))
    func aCrashDuringAQuietTurnIsReportedAsACrash() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(Self.personThenWoken([FakeLine.text("tick", messageID: "msg_2"), "#exit 3"]))
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start()
        _ = await updates.collect { $0 == .turnEnded(succeeded: true) }
        let exit = await updates.collect { if case .exited = $0 { true } else { false } }.last
        guard case let .exited(info?)? = exit else { Issue.record("expected a crash exit, got \(String(describing: exit))"); return }
        #expect(info.reason == .crashed)
    }
}
