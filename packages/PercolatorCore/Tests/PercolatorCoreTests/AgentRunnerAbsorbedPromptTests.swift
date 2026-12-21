import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// A prompt Claude folds into a task notification's turn (#992): the one `result` has task-notification origin and names
/// the prompt in `user_message_uuids`, and no other result follows.
@Suite(.timeLimit(.minutes(1))) struct AgentRunnerAbsorbedPromptTests {
    typealias Fixture = AgentRunnerWokenTurnTests.Fixture
    static let session = AgentRunnerWokenTurnTests.session

    static func absorbed(_ result: String) -> [String] {
        ["#await", FakeLine.initialize(sessionID: session), FakeLine.text("done"), result]
    }

    @Test func aPromptAbsorbedIntoANotificationsTurnEndsWithItsResultAndTheNextOneRuns() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(Self.absorbed(FakeLine.absorbedResult("done")) + ["#touch answered", "#await", FakeLine.result("next")])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start()
        #expect(await f.fake.reached("answered"))
        let first = await updates.collect { $0 == .turnEnded(succeeded: true) }
        #expect(first.filter(AgentRunnerWokenTurnTests.isTurnState) == [.turnStarted, .turnEnded(succeeded: true)])
        try await f.start("next")
        let second = await updates.collect { $0 == .turnEnded(succeeded: true) }
        #expect(second.filter(AgentRunnerWokenTurnTests.isTurnState) == [.turnStarted, .turnEnded(succeeded: true)])
        await f.runner.stop()
    }

    /// The recording: the person's turn, then a prompt sent as a background task's notification woke Claude, folded into
    /// that turn (here the daemon sends it before it reads the turn's `init`, as it did when the bug was seen).
    @Test func aRecordedPromptFoldedIntoANotificationsTurnEndsIt() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        var recorded = try ClaudeFixtures.lines("absorbed-prompt").map { String(decoding: $0, as: UTF8.self) }
        let firstResult = try #require(recorded.firstIndex { $0.contains(#""type":"result""#) })
        let last = try #require(recorded.last { $0.contains(#""type":"result""#) })
        let json = try JSONDecoder().decode(JSONValue.self, from: Data(last.utf8))
        let folded = try #require(json["user_message_uuids"]?.arrayValue?.first?.stringValue)
        recorded = recorded.map { $0.replacingOccurrences(of: folded, with: "@PROMPT@") }
        recorded.insert("#await", at: firstResult + 1)
        try f.fake.enqueue(["#await"] + recorded + ["#touch answered"])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start()
        _ = await updates.collect { $0 == .turnEnded(succeeded: true) }
        try await f.start("also this")
        #expect(await f.fake.reached("answered"))
        let second = await updates.collect { $0 == .turnEnded(succeeded: true) }
        #expect(second.filter(AgentRunnerWokenTurnTests.isTurnState) == [.turnStarted, .turnEnded(succeeded: true)])
        await f.runner.stop()
    }

    @Test func theRecordingsQueueLinesAreNotShownAsUnrecognized() throws {
        var adapter = ClaudeAdapter()
        let lines = try ClaudeFixtures.lines("absorbed-prompt")
        let queue = lines.filter { String(decoding: $0, as: UTF8.self).contains(#""type":"command_lifecycle""#) }
        #expect(!queue.isEmpty)
        for line in queue { #expect(!adapter.decode(line).contains { if case .event = $0 { true } else { false } }) }
    }

    /// A result naming only other prompts ran ahead of this one (#757): the turn goes on.
    @Test(arguments: [["11111111-1111-4111-8111-111111111111"], []])
    func aNotificationResultThatDoesNotNameThePromptKeepsTheTurnOpen(_ prompts: [String]) async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(Self.absorbed(FakeLine.absorbedResult("orphan", prompts: prompts)) + [
            "#touch answered", "#waitfile go", FakeLine.result("mine"),
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start()
        #expect(await f.fake.reached("answered"))
        #expect(await staysFalse(for: .milliseconds(200)) { await !f.runner.isInTurn })
        try f.fake.touch("go")
        let turn = await updates.collect { $0 == .turnEnded(succeeded: true) }
        #expect(turn.filter(AgentRunnerWokenTurnTests.isTurnState) == [.turnStarted, .turnEnded(succeeded: true)])
        await f.runner.stop()
    }

    /// A turn the runner holds open with no result coming (here an older Claude's absorbed prompt, which names nothing).
    static let stuck = absorbed(FakeLine.wokenResult("done")) + ["#touch answered"]

    private func make(_ clock: ManualClock) throws -> (Fixture, AgentRunner) {
        let f = try Fixture()
        return (f, AgentRunner(agentID: AgentRunnerWokenTurnTests.agent, hub: f.hub, clock: clock, report: f.log.reporter))
    }

    private func start(_ runner: AgentRunner, _ f: Fixture, _ text: String = "go") async throws {
        try await runner.startTurn(text, idleTimeout: .seconds(60), launch: { [fake = f.fake, temp = f.temp] in fake.configuration(workspace: temp.url) })
    }

    @Test func anInterruptClaudeAnswersWithoutAResultEndsTheTurnAfterTheGrace() async throws {
        let clock = ManualClock()
        let (f, runner) = try make(clock)
        defer { f.temp.remove() }
        try f.fake.enqueue(Self.stuck + ["#control {}", "#await", "#touch sent", "#waitfile go", FakeLine.result("next")])
        var updates = f.log.stream.makeAsyncIterator()
        try await start(runner, f)
        #expect(await f.fake.reached("answered"))
        await runner.interrupt()
        await clock.waitForSleepers()
        #expect(await runner.isInTurn)
        clock.advance(by: AgentRunner.interruptGrace)
        let first = await updates.collect { $0 == .turnEnded(succeeded: false) }
        #expect(first.filter(AgentRunnerWokenTurnTests.isTurnState) == [.turnStarted, .turnEnded(succeeded: false)])
        #expect(await !runner.isInTurn)
        #expect(await runner.isProcessRunning)
        try await start(runner, f, "next")
        #expect(await f.fake.reached("sent"))
        try f.fake.touch("go")
        let second = await updates.collect { $0 == .turnEnded(succeeded: true) }
        #expect(second.filter(AgentRunnerWokenTurnTests.isTurnState) == [.turnStarted, .turnEnded(succeeded: true)])
        await runner.stop()
    }

    @Test func aLateResultForAnAbandonedPromptDoesNotEndTheNextTurn() async throws {
        let clock = ManualClock()
        let (f, runner) = try make(clock)
        defer { f.temp.remove() }
        // `@PROMPT@` still names the abandoned prompt until the next `#await` reads.
        try f.fake.enqueue(Self.stuck + [
            "#control {}", "#waitfile late", FakeLine.absorbedResult("late"), "#await", "#touch sent", "#waitfile go", FakeLine.result("next"),
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await start(runner, f)
        #expect(await f.fake.reached("answered"))
        await runner.interrupt()
        await clock.waitForSleepers()
        clock.advance(by: AgentRunner.interruptGrace)
        _ = await updates.collect { $0 == .turnEnded(succeeded: false) }
        try await start(runner, f, "next")
        try f.fake.touch("late")
        #expect(await f.fake.reached("sent"))
        #expect(await staysFalse(for: .milliseconds(200)) { await !runner.isInTurn })
        try f.fake.touch("go")
        let second = await updates.collect { $0 == .turnEnded(succeeded: true) }
        #expect(second.filter(AgentRunnerWokenTurnTests.isTurnState) == [.turnStarted, .turnEnded(succeeded: true)])
        await runner.stop()
    }

    @Test func aResultWithinTheGraceEndsTheTurnAndDisarmsIt() async throws {
        let clock = ManualClock()
        let (f, runner) = try make(clock)
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#await", FakeLine.initialize(sessionID: Self.session), "#control {}", "#waitfile go", FakeLine.interrupted,
            "#await", "#touch sent", "#waitfile next", FakeLine.result("next"),
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await start(runner, f)
        await runner.interrupt()
        await clock.waitForSleepers()
        try f.fake.touch("go")
        _ = await updates.collect { $0 == .turnEnded(succeeded: false) }
        try await start(runner, f, "next")
        #expect(await f.fake.reached("sent"))
        clock.advance(by: AgentRunner.interruptGrace)
        #expect(await staysFalse(for: .milliseconds(200)) { await !runner.isInTurn })
        try f.fake.touch("next")
        _ = await updates.collect { $0 == .turnEnded(succeeded: true) }
        await runner.stop()
    }

    @Test func outputAfterTheAcknowledgementRestartsTheGrace() async throws {
        let clock = ManualClock()
        let (f, runner) = try make(clock)
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#await", FakeLine.initialize(sessionID: Self.session), "#control {}", "#waitfile more", FakeLine.text("winding down"),
            "#touch said", "#hang",
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await start(runner, f)
        await runner.interrupt()
        await clock.waitForSleepers()
        clock.advance(by: .seconds(8))
        try f.fake.touch("more")
        #expect(await f.fake.reached("said"))
        // Wait until the line was applied: it restarts the grace from here.
        #expect(await TerminalProbe.eventually { String(describing: f.hub.conversation(AgentRunnerWokenTurnTests.agent)).contains("winding down") })
        await clock.waitForSleepers()
        clock.advance(by: .seconds(8))
        #expect(await staysFalse(for: .milliseconds(200)) { await !runner.isInTurn })
        await clock.waitForSleepers()
        clock.advance(by: .seconds(2))
        _ = await updates.collect { $0 == .turnEnded(succeeded: false) }
        await runner.stop()
    }

    static let acknowledged = #"{"type":"control_response","response":{"subtype":"success","request_id":"@REQUEST@","response":{"still_queued":[]}}}"#

    private func said(_ text: String, _ f: Fixture) async -> Bool {
        await TerminalProbe.eventually { String(describing: f.hub.conversation(AgentRunnerWokenTurnTests.agent)).contains(text) }
    }

    @Test func aPromptClaudeRunsAfterTheGraceEndsTheTurnItStarts() async throws {
        let clock = ManualClock()
        let (f, runner) = try make(clock)
        defer { f.temp.remove() }
        try f.fake.enqueue(Self.stuck + [
            "#control {}", "#waitfile late", FakeLine.initialize(sessionID: Self.session), FakeLine.absorbedResult("late"), FakeLine.text("after"),
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await start(runner, f)
        #expect(await f.fake.reached("answered"))
        await runner.interrupt()
        await clock.waitForSleepers()
        clock.advance(by: AgentRunner.interruptGrace)
        _ = await updates.collect { $0 == .turnEnded(succeeded: false) }
        try f.fake.touch("late")
        #expect(await said("after", f))
        #expect(await !runner.isInTurn)
        await runner.stop()
    }

    @Test func anOldInterruptsAnswerDoesNotArmTheNextTurn() async throws {
        let clock = ManualClock()
        let (f, runner) = try make(clock)
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#await", FakeLine.initialize(sessionID: Self.session), "#await", FakeLine.interrupted,
            "#await", Self.acknowledged, FakeLine.text("acked"), "#hang",
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await start(runner, f)
        await runner.interrupt()
        _ = await updates.collect { $0 == .turnEnded(succeeded: false) }
        try await start(runner, f, "next")
        #expect(await said("acked", f))
        #expect(await !runner.isInterruptGraceArmed)
        await runner.stop()
    }

    @Test func aPermissionRequestStopsTheGrace() async throws {
        let clock = ManualClock()
        let (f, runner) = try make(clock)
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#await", FakeLine.initialize(sessionID: Self.session), "#control {}", "#waitfile ask",
            FakeLine.permission(requestID: "p1", toolUseID: "t1", command: "ls"), "#hang",
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await start(runner, f)
        await runner.interrupt()
        await clock.waitForSleepers()
        try f.fake.touch("ask")
        _ = await updates.collect { $0 == .waitingForUser }
        #expect(await !runner.isInterruptGraceArmed)
        await runner.stop()
    }

    @Test func anInterruptThatLeavesThePromptQueuedStartsNoGrace() async throws {
        let clock = ManualClock()
        let (f, runner) = try make(clock)
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#await", FakeLine.initialize(sessionID: Self.session), #"#control {"still_queued":["@PROMPT@"]}"#, FakeLine.text("acked"), "#hang",
        ])
        try await start(runner, f)
        await runner.interrupt()
        #expect(await said("acked", f))
        #expect(await !runner.isInterruptGraceArmed)
        await runner.stop()
    }

    @Test func aSubagentsOutputDoesNotRestartTheGrace() async throws {
        let clock = ManualClock()
        let (f, runner) = try make(clock)
        defer { f.temp.remove() }
        let subagent = FakeLine.text("background", messageID: "msg_sub")
            .replacingOccurrences(of: #""parent_tool_use_id":null"#, with: #""parent_tool_use_id":"toolu_task""#)
        try f.fake.enqueue(Self.stuck + ["#control {}", "#waitfile more", subagent, "#hang"])
        try await start(runner, f)
        #expect(await f.fake.reached("answered"))
        await runner.interrupt()
        await clock.waitForSleepers()
        clock.advance(by: .seconds(8))
        try f.fake.touch("more")
        #expect(await said("background", f))
        await clock.waitForSleepers()
        clock.advance(by: .seconds(2))
        #expect(await TerminalProbe.eventually { await !runner.isInTurn })
        await runner.stop()
    }

    @Test func aCrashDuringTheGraceIsACrash() async throws {
        let clock = ManualClock()
        let (f, runner) = try make(clock)
        defer { f.temp.remove() }
        try f.fake.enqueue(Self.stuck + ["#control {}", "#waitfile die", "#exit 3"])
        var updates = f.log.stream.makeAsyncIterator()
        try await start(runner, f)
        #expect(await f.fake.reached("answered"))
        await runner.interrupt()
        await clock.waitForSleepers()
        try f.fake.touch("die")
        let rest = await updates.collect { if case .exited = $0 { true } else { false } }
        #expect(rest.filter(AgentRunnerWokenTurnTests.isTurnState) == [.turnStarted])
        guard case let .exited(info?)? = rest.last else { Issue.record("expected a crash exit, got \(String(describing: rest.last))"); return }
        #expect(info.reason == .crashed)
    }

    @Test func thePromptGoesWithAnIDTheResultCanName() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(FakeLine.textTurn(reply: "hi"))
        try await f.start()
        _ = try await f.fake.waitForStdinLine(containing: #""type":"user""#)
        let line = try #require(f.fake.rawStdinLines().last { $0.contains(#""type":"user""#) })
        let json = try JSONDecoder().decode(JSONValue.self, from: Data(line.utf8))
        let id = try #require(json["uuid"]?.stringValue)
        #expect(UUID(uuidString: id) != nil)
        await f.runner.stop()
    }
}
