import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

extension AsyncStream<AgentRunnerUpdate>.Iterator {
    /// Updates until every one of `expected` has been seen (in any order), so status updates that race the turn's lifecycle
    /// can be checked without depending on their interleaving.
    mutating func collect(containing expected: [AgentRunnerUpdate]) async -> [AgentRunnerUpdate] {
        var seen: [AgentRunnerUpdate] = []
        while !expected.allSatisfy(seen.contains), let update = await next() {
            seen.append(update)
        }
        return seen
    }
}

/// The runner's control channel: the startup `initialize`/`get_settings`, live settings changes, and retiring a process
/// whose change failed.
@Suite(.timeLimit(.minutes(1))) struct AgentRunnerControlTests {
    static let agent = AgentRunnerTests.agent
    static let sessionID = "00000000-0000-4000-8000-000000000001"
    static let initializeLine = #"{"request":{"subtype":"initialize"},"request_id":"percolator-ctl-1","type":"control_request"}"#
    static let getSettingsLine = #"{"request":{"subtype":"get_settings"},"request_id":"percolator-ctl-2","type":"control_request"}"#

    struct Fixture {
        let temp: TempDir
        let fake: FakeClaude
        let hub = ConversationHub()
        let log = UpdateLog(includeStatus: true)
        let runner: AgentRunner

        init(controlTimeout: Duration = .seconds(10)) throws {
            temp = try TempDir()
            fake = try FakeClaude.make(in: temp.url)
            runner = AgentRunner(agentID: AgentRunnerControlTests.agent, hub: hub, controlTimeout: controlTimeout, report: log.reporter)
        }

        func start(_ text: String) async throws {
            try await runner.startTurn(text, idleTimeout: .seconds(60), launch: { [fake, temp] in fake.configuration(workspace: temp.url) })
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aSpawnAsksForTheCatalogAndSettingsBeforeThePrompt() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let opus = ModelInfo(value: "opus", resolvedModel: "claude-opus-5-5", displayName: "Opus", description: "Most capable", effortLevels: ["low", "high"])
        try f.fake.enqueue([
            "#control " + FakeLine.initializeResponse(models: [opus], mode: "auto"),
            "#control " + FakeLine.settingsResponse(model: "opus", effort: "high"),
            "#await", FakeLine.initialize(sessionID: Self.sessionID), FakeLine.text("Hi"), FakeLine.result("Hi"),
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        _ = await updates.collect(containing: [
            .turnEnded(succeeded: true),
            .catalog([opus]),
            .effective(AgentSettings(permissionMode: "auto")),
            .effective(AgentSettings(model: "opus", effort: "high")),
            .effective(AgentSettings(model: "claude-test", permissionMode: "default")),
        ])
        #expect(f.fake.stdinLines() == [Self.initializeLine, Self.getSettingsLine, #"{"message":{"content":"hi","role":"user"},"type":"user"}"#])
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anInitializeAnswerWithAnAccountReportsItsPlan() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let opus = ModelInfo(value: "opus", displayName: "Opus")
        try f.fake.enqueue([
            "#control " + FakeLine.initializeResponse(models: [opus], mode: "default", plan: "  Claude Pro "),
            "#control-silent",
            "#await", FakeLine.initialize(sessionID: Self.sessionID), FakeLine.result("ok"),
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        _ = await updates.collect(containing: [.turnEnded(succeeded: true), .catalog([opus]), .plan("Claude Pro")])
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anInitializeAnswerWithoutAnAccountReportsNoPlan() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let opus = ModelInfo(value: "opus", displayName: "Opus")
        try f.fake.enqueue([
            "#control " + FakeLine.initializeResponse(models: [opus], mode: "default"),
            "#control-silent",
            "#await", FakeLine.initialize(sessionID: Self.sessionID), FakeLine.result("ok"),
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        // A successful answer without a plan says so (nil), so the account's stored plan is cleared.
        _ = await updates.collect(containing: [.turnEnded(succeeded: true), .catalog([opus]), .plan(nil)])
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedInitializeDoesNotBlockTheFirstTurn() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#control-error not now", "#control-error not now",
            "#await", FakeLine.initialize(sessionID: Self.sessionID), FakeLine.result("ok"),
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        let seen = await updates.collect { $0.endsTurn }
        #expect(!seen.contains { if case .catalog = $0 { true } else { false } })
        #expect(await f.runner.isProcessRunning)
        #expect(f.fake.launches().count == 1)
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnansweredStartupRequestTimingOutDoesNotRetireTheProcess() async throws {
        let f = try Fixture(controlTimeout: .milliseconds(200))
        defer { f.temp.remove() }
        // The turn outlasts the control deadline, so both startup requests have timed out by the time it ends.
        try f.fake.enqueue([
            "#control-silent", "#control-silent",
            "#await", FakeLine.initialize(sessionID: Self.sessionID), "#sleep 1", FakeLine.result("ok"),
            "#await", FakeLine.result("again"),
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        _ = await updates.collect { $0.endsTurn }
        #expect(await f.runner.isProcessRunning)
        try await f.start("again")
        _ = await updates.collect { $0.endsTurn }
        #expect(f.fake.launches().count == 1)
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func applyWhileIdleSendsEachChangedFieldThenReadsTheSettings() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#await", FakeLine.initialize(sessionID: Self.sessionID), FakeLine.result("ok"),
            "#control {}", "#control {}", #"#control {"mode":"plan"}"#,
            "#control " + FakeLine.settingsResponse(model: "claude-sonnet-5", effort: "low"),
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        _ = await updates.collect { $0.endsTurn }

        #expect(await f.runner.apply(AgentSettings(model: "sonnet", effort: "low", permissionMode: "plan")))
        let lines = f.fake.stdinLines()
        #expect(Array(lines.suffix(4)) == [
            #"{"request":{"model":"sonnet","subtype":"set_model"},"request_id":"percolator-ctl-3","type":"control_request"}"#,
            #"{"request":{"settings":{"effortLevel":"low"},"subtype":"apply_flag_settings"},"request_id":"percolator-ctl-4","type":"control_request"}"#,
            #"{"request":{"mode":"plan","subtype":"set_permission_mode"},"request_id":"percolator-ctl-5","type":"control_request"}"#,
            #"{"request":{"subtype":"get_settings"},"request_id":"percolator-ctl-6","type":"control_request"}"#,
        ])
        _ = await updates.collect(containing: [.effective(AgentSettings(model: "claude-sonnet-5", effort: "low", permissionMode: "plan"))])
        #expect(await f.runner.isProcessRunning)
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func applyMidTurnWritesAtOnce() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        // The turn's result only comes after the change was answered, so the change was sent mid-turn.
        try f.fake.enqueue([
            "#await", FakeLine.initialize(sessionID: Self.sessionID), FakeLine.text("thinking"),
            "#control {}", "#control " + FakeLine.settingsResponse(model: "haiku", effort: nil), FakeLine.result("ok"),
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        #expect(await f.runner.isInTurn)
        #expect(await f.runner.apply(AgentSettings(model: "haiku")))
        _ = await updates.collect(containing: [.effective(AgentSettings(model: "haiku")), .turnEnded(succeeded: true)])
        #expect(await f.runner.isProcessRunning)
        await f.runner.stop()
    }

    /// Claude's `init` after a compaction names the model the turn began with, not one switched to meanwhile.
    @Test(.timeLimit(.minutes(1)))
    func aLaterInitOfTheTurnDoesNotUndoAChangeMadeInIt() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#await", FakeLine.initialize(sessionID: Self.sessionID), FakeLine.text("compacting"),
            "#control {}", "#control " + FakeLine.settingsResponse(model: "haiku", effort: nil),
            FakeLine.initialize(sessionID: Self.sessionID), FakeLine.result("ok"),
            // The next turn's init is believed again.
            "#await", FakeLine.initialize(sessionID: Self.sessionID), FakeLine.result("again"),
        ])
        var updates = f.log.stream.makeAsyncIterator()
        func effective(after seen: [AgentRunnerUpdate], from start: AgentSettings) -> AgentSettings {
            seen.reduce(start) { current, update in
                if case .effective(let reported) = update { reported.over(current) } else { current }
            }
        }
        try await f.start("hi")
        #expect(await f.runner.apply(AgentSettings(model: "haiku")))
        let first = effective(after: await updates.collect { $0.endsTurn }, from: AgentSettings())
        #expect(first.model == "haiku")
        #expect(first.permissionMode == "default")

        try await f.start("again")
        let second = effective(after: await updates.collect { $0.endsTurn }, from: first)
        #expect(second.model == "claude-test")
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func applyWithNothingRunningSendsNothing() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        #expect(await f.runner.apply(AgentSettings(model: "opus", permissionMode: "plan")))
        #expect(f.fake.stdinLines().isEmpty)
        #expect(f.fake.launches().isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusedChangeRetiresAnIdleProcessAndTheNextPromptRelaunches() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(["#await", FakeLine.initialize(sessionID: Self.sessionID), FakeLine.result("ok"), "#control-error unknown model"])
        try f.fake.enqueue(FakeLine.textTurn(sessionID: Self.sessionID, reply: "again"))
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        _ = await updates.collect { $0.endsTurn }

        #expect(await !f.runner.apply(AgentSettings(model: "nonsense")))
        _ = await updates.collect { $0 == .exited(nil) }
        #expect(await !f.runner.isProcessRunning)
        try await f.start("again")
        _ = await updates.collect { $0.endsTurn }
        #expect(f.fake.launches().count == 2)
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnansweredChangeMidTurnRetiresAtTheTurnEndNotBefore() async throws {
        let f = try Fixture(controlTimeout: .milliseconds(300))
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#await", FakeLine.initialize(sessionID: Self.sessionID), FakeLine.text("working"),
            "#control-silent", "#waitfile release", FakeLine.result("ok"),
        ])
        try f.fake.enqueue(FakeLine.textTurn(sessionID: Self.sessionID, reply: "again"))
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")

        #expect(await !f.runner.apply(AgentSettings(model: "opus")))
        #expect(await f.runner.isProcessRunning, "a timeout mid-turn doesn't end the turn")
        #expect(await f.runner.isInTurn)
        try f.fake.touch("release")
        let seen = await updates.collect { $0 == .exited(nil) }
        let ended = try #require(seen.firstIndex { $0.endsTurn })
        #expect(ended < seen.count - 1, "retired after the turn ended")
        #expect(await !f.runner.isProcessRunning)
        try await f.start("again")
        _ = await updates.collect { $0.endsTurn }
        #expect(f.fake.launches().count == 2)
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aProcessExitWhileAChangeIsPendingFailsItWithoutWaitingOutTheTimeout() async throws {
        let f = try Fixture(controlTimeout: .seconds(30))
        defer { f.temp.remove() }
        try f.fake.enqueue(["#await", FakeLine.initialize(sessionID: Self.sessionID), FakeLine.result("ok"), "#control-silent", "#exit 0"])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        _ = await updates.collect { $0.endsTurn }

        let started = ContinuousClock.now
        #expect(await !f.runner.apply(AgentSettings(model: "opus")))
        #expect(ContinuousClock.now - started < .seconds(15))
        _ = await updates.collect { $0 == .exited(nil) }
        #expect(await !f.runner.isProcessRunning)
    }

    @Test(.timeLimit(.minutes(1)))
    func usageAndContextUpdatesAreForwarded() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#await", FakeLine.initialize(sessionID: Self.sessionID),
            FakeLine.assistantUsage(input: 10, cacheRead: 20, cacheCreation: 30, output: 40),
            FakeLine.rateLimit(status: "allowed", type: "five_hour", resetsAt: 1_792_191_600, fiveHour: (0.25, 1_792_191_600), sevenDay: nil),
            FakeLine.result(contextWindow: 200_000),
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        let seen = await updates.collect { $0.endsTurn }
        #expect(seen.contains(.contextUsage(100)))
        #expect(seen.contains(.contextWindow(200_000, model: "claude-test")))
        #expect(seen.contains(.usageWindows(fiveHour: UsageWindow(utilization: 0.25, resetsAt: Date(timeIntervalSince1970: 1_792_191_600), durationMinutes: 300), sevenDay: nil)))
        await f.runner.stop()
    }
}
