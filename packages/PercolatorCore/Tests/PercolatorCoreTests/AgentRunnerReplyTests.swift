import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `.replied` (#582): the first main-thread assistant text of each turn is reported once, mid-turn, so a session's re-title
/// need not wait for a long turn's end.
@Suite(.timeLimit(.minutes(1))) struct AgentRunnerReplyTests {
    typealias Fixture = AgentRunnerTests.Fixture
    static let subagentText = #"{"type":"assistant","message":{"id":"msg_s","role":"assistant","content":[{"type":"text","text":"sub"}]},"parent_tool_use_id":"toolu_9"}"#

    @Test(.timeLimit(.minutes(1)))
    func theFirstMainThreadTextOfEachTurnIsReportedOnceBeforeItsEnd() async throws {
        let f = try Fixture(includeReplied: true)
        defer { f.temp.remove() }
        try f.fake.enqueue(
            ["#await", FakeLine.initialize(), FakeLine.toolUse(id: "toolu_1", command: "ls", messageID: "msg_0"), Self.subagentText,
             FakeLine.text("one", messageID: "msg_1"), FakeLine.text("two", messageID: "msg_2"), FakeLine.result("two")]
                + FakeLine.textTurn(reply: "three")
        )
        var updates = f.log.stream.makeAsyncIterator()

        try await f.start("hi")
        let first = await updates.collect { $0.endsTurn }
        #expect(first.filter { $0 == .replied }.count == 1)
        let replied = try #require(first.firstIndex(of: .replied))
        #expect(replied < first.count - 1)

        try await f.start("again")
        #expect(await updates.collect { $0.endsTurn }.filter { $0 == .replied }.count == 1)
    }

    /// Tool calls and a subagent's text are not the agent's reply: a turn with only those reports none.
    @Test(.timeLimit(.minutes(1)))
    func aTurnWithoutMainThreadTextReportsNoReply() async throws {
        let f = try Fixture(includeReplied: true)
        defer { f.temp.remove() }
        try f.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.toolUse(id: "toolu_1", command: "ls"), Self.subagentText, FakeLine.result("")])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        #expect(!(await updates.collect { $0.endsTurn }).contains(.replied))
    }

    /// A housekeeping turn (#449) has no reply to name a session from.
    @Test(.timeLimit(.minutes(1)))
    func aHousekeepingTurnReportsNoReply() async throws {
        let f = try Fixture(includeReplied: true)
        defer { f.temp.remove() }
        try f.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.text("Compacted."), FakeLine.result("Compacted.")])
        var updates = f.log.stream.makeAsyncIterator()
        let launch = f.launch
        try await f.runner.startTurn("/compact", idleTimeout: .seconds(60), kind: .idleCompaction, launchWithSettings: {
            LaunchPlan(configuration: try await launch(), settings: AgentSettings(), conversation: .new(id: nil))
        })
        #expect(!(await updates.collect { $0 == .housekeeping(false) }).contains(.replied))
    }
}
