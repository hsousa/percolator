import Foundation
@testable import PercolatorCore
import PercolatorProtocol
import Testing

/// #868 acceptance: rows written live from real runner runs (FakeClaude, FakeCodex) rebuild the conversation the hub
/// holds.
@Suite(.timeLimit(.minutes(1))) struct ConversationLogLiveTests {
    static let agent = ConversationLogTests.agent

    static func expectRebuildMatches(_ rig: ConversationLogRig) async throws {
        rig.log.recorder.finish(Self.agent)
        let stored = await rig.stored(Self.agent)
        let live = rig.hub.conversation(Self.agent)
        #expect(stored.count == 1)
        #expect(!live.items.isEmpty)
        #expect(try ConversationLogRig.wire(stored.first?.items ?? []) == ConversationLogRig.wire(live.items))
        #expect(try ConversationLogRig.wire(stored.first?.toolResults ?? [:]) == ConversationLogRig.wire(live.toolResults))
    }

    @Test func aFakeClaudeRunRebuildsTheLiveConversation() async throws {
        let rig = try await ConversationLogRig()
        defer { rig.temp.remove() }
        let fake = try FakeClaude.make(in: rig.temp.url)
        let recorded = try ClaudeFixtures.lines("thinking-and-tool").map { String(decoding: $0, as: UTF8.self) }
        try fake.enqueue(["#await"] + recorded)
        let log = UpdateLog()
        let runner = AgentRunner(agentID: Self.agent, hub: rig.hub, now: { ConversationLogTests.stamp }, report: log.reporter)
        var updates = log.stream.makeAsyncIterator()
        try await runner.startTurn("go", idleTimeout: .seconds(60)) { [fake, temp = rig.temp] in fake.configuration(workspace: temp.url) }
        _ = await updates.collect { $0.endsTurn }
        await runner.stop()
        try await Self.expectRebuildMatches(rig)
    }

    @Test func aFakeCodexRunRebuildsTheLiveConversation() async throws {
        let rig = try await ConversationLogRig()
        defer { rig.temp.remove() }
        let fake = try FakeCodex.make(in: rig.temp.url)
        try fake.enqueue(fixture: "turn")
        let log = UpdateLog(includeStatus: true)
        let runner = AgentRunner(agentID: Self.agent, hub: rig.hub, makeConnection: { CodexConnection() }, report: log.reporter)
        var updates = log.stream.makeAsyncIterator()
        try await runner.startTurn("Run `ls -la`", idleTimeout: .seconds(60), launchWithSettings: { [fake, temp = rig.temp] in
            LaunchPlan(
                configuration: fake.configuration(workspace: temp.url), settings: AgentSettings(effort: "medium", permissionMode: "auto"),
                conversation: .new(id: nil)
            )
        })
        _ = await updates.collect { $0 == .turnEnded(succeeded: true) || AgentRunnerSeamTests.isExit($0) }
        await runner.stop()
        try await Self.expectRebuildMatches(rig)
        #expect(await rig.log.conversations(of: Self.agent).first?.conversation.toolResults.isEmpty == false)
    }
}
