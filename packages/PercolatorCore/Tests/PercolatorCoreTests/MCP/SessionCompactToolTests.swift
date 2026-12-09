import Foundation
import Testing
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorMCPKit
@testable import PercolatorCore

/// `session_compact` (#905): an agent queues the compaction of its own conversation; the daemon admits `agent.compact`
/// from a tool connection only for the agent the server was launched for.
@Suite(.timeLimit(.minutes(1))) struct SessionCompactToolTests {
    private typealias Rig = ToolConnectionTests.Rig

    private static func run(_ context: FakeToolContext, _ arguments: String) async -> (text: String?, isError: Bool?) {
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, "session_compact", arguments: arguments)
        await harness.finish()
        return result
    }

    @Test func theFocusAndMinimumAreSentTrimmed() async throws {
        let context = FakeToolContext()
        let result = await Self.run(context, #"{"focus": "  keep the plan\n", "min_tokens": 80000, "next": ""}"#)
        #expect(result.isError == false)
        #expect(result.text?.contains("Compaction queued") == true)
        #expect(result.text?.contains("120k") == true, "the answer says what the context holds")
        #expect(await context.workspaceCalls == [.compact(focus: "keep the plan", minTokens: 80_000, next: nil)])
    }

    @Test func nextIsSentTrimmedAndTheAnswerSaysWhatFollows() async throws {
        let context = FakeToolContext()
        let result = await Self.run(context, #"{"next": "  run the tests\n"}"#)
        #expect(result.isError == false)
        #expect(result.text?.contains("prompted with your `next`") == true, "\(result.text ?? "")")
        #expect(await context.workspaceCalls == [.compact(focus: nil, minTokens: nil, next: "run the tests")])
        let bare = await Self.run(context, #"{"next": ""}"#)
        #expect(bare.text?.contains("stay idle") == true, "\(bare.text ?? "")")
    }

    @Test func aBlankNextIsNoNext() async throws {
        let context = FakeToolContext()
        #expect(await Self.run(context, #"{"next": "  "}"#).isError == false)
        #expect(await context.workspaceCalls == [.compact(focus: nil, minTokens: nil, next: nil)])
    }

    @Test func aTooLongNextSendsNothing() async throws {
        let context = FakeToolContext()
        let long = String(repeating: "a", count: AgentCompactParams.maxNextLength + 1)
        #expect(await Self.run(context, #"{"next": "\#(long)"}"#).isError == true)
        #expect(await context.workspaceCalls.isEmpty)
    }

    @Test func noArgumentsCompactsWithoutFocus() async throws {
        let context = FakeToolContext()
        #expect(await Self.run(context, #"{"next": ""}"#).isError == false)
        #expect(await context.workspaceCalls == [.compact(focus: nil, minTokens: nil, next: nil)])
    }

    @Test func aSmallContextAndAQueuedCompactionAreSaidSo() async throws {
        let context = FakeToolContext()
        await context.setCompactAnswer(AgentCompactResult(queued: false, contextTokens: 42_000, skipped: .small))
        let small = await Self.run(context, #"{"min_tokens": 80000, "next": ""}"#)
        #expect(small.isError == false)
        #expect(small.text?.contains("Not compacted") == true && small.text?.contains("42k") == true, "\(small.text ?? "")")
        await context.setCompactAnswer(AgentCompactResult(queued: false, contextTokens: nil, skipped: .alreadyQueued))
        let queued = await Self.run(context, #"{"next": ""}"#)
        #expect(queued.text?.contains("already queued") == true && queued.text?.contains("unknown") == true, "\(queued.text ?? "")")
    }

    @Test(arguments: ["{}", #"{"focus": "x"}"#, #"{"focus": 3, "next": ""}"#, #"{"next": 3}"#, #"{"min_tokens": -1, "next": ""}"#, #"{"min_tokens": "x", "next": ""}"#, #"{"min_tokens": 1.5, "next": ""}"#, #"{"other": 1, "next": ""}"#])
    func aBadArgumentSendsNothing(arguments: String) async throws {
        let context = FakeToolContext()
        let result = await Self.run(context, arguments)
        #expect(result.isError == true, "\(arguments)")
        #expect(await context.workspaceCalls.isEmpty)
    }

    @Test func aTooLongFocusSendsNothing() async throws {
        let context = FakeToolContext()
        let long = String(repeating: "a", count: WorkspaceTools.maxCompactFocusLength + 1)
        #expect(await Self.run(context, #"{"focus": "\#(long)", "next": ""}"#).isError == true)
        #expect(await context.workspaceCalls.isEmpty)
    }

    @Test func aDaemonRefusalIsTheToolError() async throws {
        let context = FakeToolContext()
        await context.fail(with: ToolError("This agent's provider can't compact its conversation"))
        let result = await Self.run(context, #"{"next": ""}"#)
        #expect(result.isError == true)
        #expect(result.text?.contains("can't compact") == true)
    }

    private static func session(_ rig: Rig, agent: Bool = true) async throws -> DaemonSession {
        let scope = try rig.scope(of: rig.mine)
        let token = await rig.tokens.mint(scope: scope)
        return DaemonSession(socket: rig.socket, token: token, sessionID: rig.mine.id, agentID: agent ? scope.agentID : nil)
    }

    /// Through the real daemon: the agent's own context is below `min_tokens`, so nothing is queued and the size comes back.
    @Test func theToolAsksTheDaemonAboutItsOwnAgent() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        _ = try await rig.f.store.updateSession(rig.mine.id) { $0.agents[0].context = ContextUsage(usedTokens: 50_000) }
        let result = try await Self.session(rig).compactSession(focus: "keep the plan", minTokens: 100_000, next: nil)
        #expect(result == AgentCompactResult(queued: false, contextTokens: 50_000, skipped: .small))
    }

    @Test func aServerLaunchedWithoutAnAgentCannotCompact() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        await #expect(throws: ToolError.self) { try await Self.session(rig, agent: false).compactSession(focus: nil, minTokens: nil, next: nil) }
    }

    @Test func aProviderThatCantCompactIsTheToolError() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        _ = try await rig.f.store.updateSession(rig.mine.id) { $0.agents[0].provider = ProviderID(rawValue: "ghost") }
        await #expect(throws: (any Error).self) { try await Self.session(rig).compactSession(focus: nil, minTokens: nil, next: nil) }
    }

    /// A connection that skips the tool: another agent's compaction is refused.
    @Test func theDaemonRefusesAnotherAgent() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let token = await rig.tokens.mint(scope: try rig.scope(of: rig.mine))
        let (client, response) = try await ToolConnectionTests.hello(rig, kind: .tool, token: token)
        defer { Task { await client.close() } }
        guard case .welcome = response else { Issue.record("expected welcome, got \(response)"); return }
        let theirs = try #require(rig.other.agents.first?.id)
        guard case .failure(let error) = try await client.request(.agentCompact(AgentCompactParams(agentID: theirs))) else {
            Issue.record("another agent's compaction passed"); return
        }
        #expect(error.message.contains("not allowed for this tool"), "\(error.message)")
    }
}
