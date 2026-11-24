import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// #941: the session keeps what the person answered, for the marks on the call rows.
@MainActor @Suite(.timeLimit(.minutes(1))) struct AgentSessionDecisionTests {
    static let agent = AgentID(host: HostID(rawValue: "t"), local: "a")
    static let bash = PermissionRequest(id: "r", toolName: "Bash", toolUseID: "tool-1", input: .null, description: nil, questions: nil)

    func makeSession(_ source: FakeAgentSource) -> AgentSession {
        AgentSession(agent: Self.agent, source: { source }, flushInterval: .zero, backoff: Backoff(initial: .milliseconds(1), maximum: .milliseconds(1)))
    }

    /// A live session with `bash` pending.
    func pendingSession(_ source: FakeAgentSource) async -> AgentSession {
        let (stream, _) = FakeAgentSource.makeStream()
        let snapshot = ConversationSnapshot(agentID: Self.agent, conversation: Conversation(pendingRequests: [Self.bash]), seq: 1)
        source.enqueue(.stream(snapshot, stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        return session
    }

    @Test func aSentApprovalLeavesItsMark() async {
        let source = FakeAgentSource()
        let session = await pendingSession(source)
        #expect(await session.respond(to: "r", decision: .deny(message: nil)))
        #expect(session.decisions.tools == ["tool-1": .denied])
        await session.stop()
    }

    @Test func aFailedAnswerLeavesNoMark() async {
        let source = FakeAgentSource()
        let session = await pendingSession(source)
        source.failResponds(with: ProtocolError(code: .internalError, message: "boom"))
        #expect(await session.respond(to: "r", decision: .allow) == false)
        #expect(session.decisions == DecisionLog())
        await session.stop()
    }

    @Test func spawnAndHeldAnswersMarkTheirOpenCalls() async {
        let source = FakeAgentSource()
        let (stream, _) = FakeAgentSource.makeStream()
        let calls: [ConversationItem] = [
            .assistant(AssistantMessage(id: "m1", parentToolUseID: nil, blocks: [.toolUse(ToolUse(id: "sp", name: "mcp__p__session_create", input: .null))])),
            .assistant(AssistantMessage(id: "m2", parentToolUseID: nil, blocks: [.toolUse(ToolUse(id: "se", name: "mcp__p__session_send", input: .null))])),
        ]
        source.enqueue(.stream(ConversationSnapshot(agentID: Self.agent, conversation: Conversation(items: calls), seq: 1), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        session.recordSpawnDecision(allowed: true)
        session.recordHeldDecision(released: false)
        #expect(session.decisions.tools == ["sp": .allowed, "se": .dropped])
        await session.stop()
    }
}
