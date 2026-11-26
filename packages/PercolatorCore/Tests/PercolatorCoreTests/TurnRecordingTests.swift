import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Every `TurnResult` a runner publishes carries when the turn ended and its cache TTL (#869): the store keeps them, and
/// idle compaction re-arms from them at startup.
@Suite(.timeLimit(.minutes(1))) struct TurnRecordingTests {
    private static let agent = AgentRunnerTests.agent
    private static let session = "00000000-0000-4000-8000-000000000001"

    private func results(_ f: AgentRunnerTests.Fixture) -> [TurnResult] {
        f.hub.conversation(Self.agent).items.compactMap { if case .turnResult(let result) = $0 { result } else { nil } }
    }

    @Test func aNormalTurnsResultCarriesWhenItEnded() async throws {
        let f = try AgentRunnerTests.Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(FakeLine.textTurn(sessionID: Self.session, reply: "Hello"))
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        _ = await updates.collect { $0.endsTurn }

        let results = results(f)
        #expect(results.count == 1)
        #expect(results.first?.isError == false)
        #expect(results.first?.endedAt == AgentRunnerTests.stamp)
        #expect(results.first?.cacheTTL == nil, "no reply reported a cache TTL")
        await f.runner.stop()
    }

    @Test func anErrorResultCarriesItsTextAndEnd() async throws {
        let f = try AgentRunnerTests.Fixture()
        defer { f.temp.remove() }
        let text = "/foo isn't available in this environment."
        try f.fake.enqueue(["#await", FakeLine.initialize(sessionID: Self.session), FakeLine.errorResult(text)])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("/foo")
        _ = await updates.collect { $0.endsTurn }

        #expect(results(f).map(\.text) == [text])
        #expect(results(f).first?.endedAt == AgentRunnerTests.stamp)
        await f.runner.stop()
    }

    @Test func aStoppedTurnPublishesTheSyntheticResult() async throws {
        let f = try AgentRunnerTests.Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(["#await", FakeLine.initialize(sessionID: Self.session), FakeLine.text("partial"), "#hang"])
        try await f.start("go")
        #expect(await waitFor { f.hub.conversation(Self.agent).items.count >= 2 }, "the turn never started streaming")
        await f.runner.stop()

        #expect(results(f).map(\.subtype) == ["stopped"])
        #expect(results(f).first?.endedAt == AgentRunnerTests.stamp)
    }

    /// A daemon shutdown's stop (`recordStop: false`) publishes no "stopped" result: the store would keep it, and the
    /// restart reconciles the turn with its own row.
    @Test func aShutdownStopPublishesNoStoppedResult() async throws {
        let f = try AgentRunnerTests.Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(["#await", FakeLine.initialize(sessionID: Self.session), FakeLine.text("partial"), "#hang"])
        try await f.start("go")
        #expect(await waitFor { f.hub.conversation(Self.agent).items.count >= 2 }, "the turn never started streaming")
        await f.runner.stop(recordStop: false)

        #expect(results(f).isEmpty)
    }
}
