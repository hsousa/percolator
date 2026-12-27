import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// A process that never says anything in its protocol (#1642: a `claude` that no longer starts non-interactively), and what the
/// runner passes its connection at launch.
@Suite(.timeLimit(.minutes(1))) struct AgentRunnerSilenceTests {
    static let sessionID = AgentRunnerControlTests.sessionID

    struct Fixture {
        let temp: TempDir
        let fake: FakeClaude
        let hub = ConversationHub()
        let log = UpdateLog()
        let clock = ManualClock()
        let runner: AgentRunner

        init(report: AgentRunner.Reporter? = nil) throws {
            temp = try TempDir()
            fake = try FakeClaude.make(in: temp.url)
            runner = AgentRunner(agentID: AgentRunnerTests.agent, hub: hub, silenceClock: clock, report: report ?? log.reporter)
        }

        func start(_ text: String, environment: [String: String] = [:]) async throws {
            try await runner.startTurn(text, idleTimeout: .seconds(60), launch: { [fake, temp] in
                var configuration = fake.configuration(workspace: temp.url)
                configuration.environment.merge(environment) { _, new in new }
                return configuration
            })
        }

        var items: [ConversationItem] { hub.conversation(AgentRunnerTests.agent).items }
    }

    /// An interactive screen isn't the protocol: only a JSON line counts as an answer.
    @Test(arguments: [[], ["Welcome to Claude Code!"]])
    func aProcessThatNeverAnswersFailsTheTurnAndTheNextOneRelaunches(printed: [String]) async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(printed + ["#touch printed", "#hang"])
        try f.fake.enqueue(["#await", FakeLine.initialize(sessionID: Self.sessionID), FakeLine.result("ok")])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        #expect(await f.fake.reached("printed"))
        await f.clock.waitForSleepers()
        f.clock.advance(by: AgentRunner.silenceLimit - .seconds(1))
        #expect(await f.runner.isInTurn)
        f.clock.advance(by: .seconds(1))
        let seen = await updates.collect { $0.endsTurn }
        #expect(seen.last == .turnEnded(succeeded: false))
        #expect(await TerminalProbe.eventually { await !f.runner.isProcessRunning })
        let message = AgentRunner.silentMessage("Claude")
        #expect(message.contains("2 minutes"))
        #expect(f.items.contains { if case .turnResult(let result) = $0 { result.isError && result.text == message } else { false } })

        try await f.start("again")
        #expect(await updates.collect { $0.endsTurn }.last == .turnEnded(succeeded: true))
        #expect(f.fake.launches().count == 2)
        await f.runner.stop()
    }

    /// What it wrote to stderr is the only clue: it is quoted, and a login error there flags the account.
    @Test func aSilentProcessesStderrIsReported() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(["#stderr waiting", "#stderr Please run /login", "#touch printed", "#hang"])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        #expect(await f.fake.reached("printed"))
        #expect(await TerminalProbe.eventually { await f.runner.stderrText?.contains("/login") == true })
        await f.clock.waitForSleepers()
        f.clock.advance(by: AgentRunner.silenceLimit)
        #expect(await updates.collect { $0.endsTurn }.contains(.authFailed))
        let expected = AgentRunner.silentMessage("Claude") + " Its last error output: Please run /login"
        #expect(f.items.contains { if case .turnResult(let result) = $0 { result.text == expected } else { false } })
        await f.runner.stop()
    }

    /// The limit passing while a prompt is being started can't end a turn yet: it runs again, so that prompt never hangs.
    @Test func theLimitPassingDuringAStartRunsAgain() async throws {
        let log = UpdateLog()
        let gate = ReportGate { $0 == .turnStarted }
        let reporter = log.reporter
        let f = try Fixture(report: { update in
            await gate.pass(update)
            await reporter(update)
        })
        defer { f.temp.remove() }
        try f.fake.enqueue(["#hang"])
        var updates = log.stream.makeAsyncIterator()
        async let started: Void = f.start("hi")
        #expect(await TerminalProbe.eventually { gate.entered })
        await f.clock.waitForSleepers()
        f.clock.advance(by: AgentRunner.silenceLimit)
        await f.clock.waitForSleepers()
        gate.release()
        try await started
        f.clock.advance(by: AgentRunner.silenceLimit)
        #expect(await updates.collect { $0.endsTurn }.last == .turnEnded(succeeded: false))
        await f.runner.stop()
    }

    @Test func aProcessThatSaidSomethingIsLeftAlone() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        // Any protocol line, here the hook the turn then waits on.
        try f.fake.enqueue([
            #"{"type":"system","subtype":"hook_started"}"#, "#await", "#touch working", "#waitfile go",
            FakeLine.initialize(sessionID: Self.sessionID), FakeLine.result("ok"),
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        #expect(await f.fake.reached("working"))
        #expect(await TerminalProbe.eventually { f.clock.sleeperCount == 0 })
        f.clock.advance(by: AgentRunner.silenceLimit * 2)
        #expect(await f.runner.isInTurn)
        try f.fake.touch("go")
        #expect(await updates.collect { $0.endsTurn }.last == .turnEnded(succeeded: true))
        await f.runner.stop()
    }

    @Test func stoppingASilentProcessDropsItsLimit() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(["#hang"])
        try await f.start("hi")
        await f.clock.waitForSleepers()
        await f.runner.stop()
        #expect(await TerminalProbe.eventually { f.clock.sleeperCount == 0 })
        #expect(await !f.runner.isInTurn)
    }

    /// The connection hears the launch's environment: bare mode the person chose isn't reported.
    @Test(arguments: [false, true])
    func aBareStartIsReportedInTheConversationUnlessChosen(chosen: Bool) async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let bare = String(decoding: ClaudeBareModeTests.initLine(tools: ["Bash", "Edit", "Read"], memory: false), as: UTF8.self)
        try f.fake.enqueue(["#await", bare, FakeLine.result("ok")])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi", environment: chosen ? [ClaudeBareMode.variable: "1"] : [:])
        // The turn goes on: an API key still works in bare mode.
        #expect(await updates.collect { $0.endsTurn }.last == .turnEnded(succeeded: true))
        let reported = f.items.contains { if case .notice(let notice) = $0 { notice.level == .error } else { false } }
        #expect(reported != chosen)
        await f.runner.stop()
    }
}
