import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Every `TurnResult` a runner publishes is also appended to the agent's `TurnLog`.
@Suite(.timeLimit(.minutes(1))) struct TurnRecordingTests {
    private static let agent = AgentRunnerTests.agent
    private static let session = "00000000-0000-4000-8000-000000000001"

    private func makeLog(in temp: TempDir) -> TurnLog {
        TurnLog(directory: temp.url.appending(path: "turns", directoryHint: .isDirectory))
    }

    private func lastResult(_ f: AgentRunnerTests.Fixture) -> TurnResult? {
        for item in f.hub.conversation(Self.agent).items.reversed() {
            if case .turnResult(let result) = item { return result }
        }
        return nil
    }

    @Test(.timeLimit(.minutes(1)))
    func aNormalTurnRecordsExactlyTheResultItPublished() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let log = makeLog(in: temp)
        let f = try AgentRunnerTests.Fixture(turnLog: log)
        defer { f.temp.remove() }
        try f.fake.enqueue(FakeLine.textTurn(sessionID: Self.session, reply: "Hello"))
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        _ = await updates.collect { $0.endsTurn }

        let entries = log.read(Self.agent)
        #expect(entries.count == 1)
        #expect(entries.first?.result == lastResult(f))
        #expect(entries.first?.result.isError == false)
        #expect(entries.first.map { abs($0.at.timeIntervalSince(AgentRunnerTests.stamp)) < 0.01 } == true)
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aStoppedTurnRecordsTheSyntheticResult() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let log = makeLog(in: temp)
        let f = try AgentRunnerTests.Fixture(turnLog: log)
        defer { f.temp.remove() }
        try f.fake.enqueue(["#await", FakeLine.initialize(sessionID: Self.session), FakeLine.text("partial"), "#hang"])
        try await f.start("go")
        for _ in 0 ..< 250 where f.hub.conversation(Self.agent).items.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(f.hub.conversation(Self.agent).items.count >= 2, "the turn never started streaming")
        await f.runner.stop()

        let stopped = TurnResult(isError: true, subtype: "stopped", text: "Stopped by Percolator", durationMs: nil, costUSD: nil)
        #expect(log.read(Self.agent).map(\.result) == [stopped])
    }

    @Test(.timeLimit(.minutes(1)))
    func anErrorResultIsRecordedWithItsText() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let log = makeLog(in: temp)
        let f = try AgentRunnerTests.Fixture(turnLog: log)
        defer { f.temp.remove() }
        let text = "/foo isn't available in this environment."
        try f.fake.enqueue(["#await", FakeLine.initialize(sessionID: Self.session), FakeLine.errorResult(text)])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("/foo")
        _ = await updates.collect { $0.endsTurn }

        let entries = log.read(Self.agent)
        #expect(entries.count == 1)
        #expect(entries.first?.result.isError == true)
        #expect(entries.first?.result.text == text)
        #expect(entries.first?.result == lastResult(f))
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func withoutALogATurnStillCompletes() async throws {
        let f = try AgentRunnerTests.Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(FakeLine.textTurn(sessionID: Self.session, reply: "Hello"))
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        _ = await updates.collect { $0.endsTurn }
        #expect(lastResult(f) != nil)
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnwritableLogNeitherStopsTheTurnNorTheConversation() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        // The log's directory sits under a regular file, so it can never be created.
        let blocker = temp.url.appending(path: "blocker")
        try Data("x".utf8).write(to: blocker)
        let log = TurnLog(directory: blocker.appending(path: "turns", directoryHint: .isDirectory))
        let f = try AgentRunnerTests.Fixture(turnLog: log)
        defer { f.temp.remove() }
        try f.fake.enqueue(FakeLine.textTurn(sessionID: Self.session, reply: "One") + ["#await", FakeLine.text("Two", messageID: "msg_2"), FakeLine.result("Two")])
        var updates = f.log.stream.makeAsyncIterator()

        try await f.start("first")
        #expect(await updates.collect { $0.endsTurn }.last == .turnEnded(succeeded: true))
        #expect(lastResult(f) != nil)
        try await f.start("second")
        #expect(await updates.collect { $0.endsTurn }.last == .turnEnded(succeeded: true))
        let results = f.hub.conversation(Self.agent).items.filter { if case .turnResult = $0 { true } else { false } }
        #expect(results.count == 2)
        #expect(log.read(Self.agent).isEmpty)
        await f.runner.stop()
    }
}

@Suite(.timeLimit(.minutes(1))) struct SupervisorTurnRecordingTests {
    @Test(.timeLimit(.minutes(1)))
    func aSupervisorWithPathsRecordsIntoTheProjectsTurnsDirectory() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(FakeLine.textTurn(reply: "Hi"))
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "hello"))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)

        let log = TurnLog(directory: f.paths.projectDirectory(session.projectID).appending(path: "turns", directoryHint: .isDirectory))
        #expect(await TerminalProbe.eventually { log.read(agent).count == 1 })
        #expect(log.read(agent).first?.result.isError == false)
        await f.agents.stop([agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func aSupervisorWithoutPathsRecordsNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(FakeLine.textTurn(reply: "Hi"))
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "hello"))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)

        let turns = f.paths.projectDirectory(session.projectID).appending(path: "turns", directoryHint: .isDirectory)
        #expect(!FileManager.default.fileExists(atPath: turns.path))
        await f.agents.stop([agent])
    }
}
