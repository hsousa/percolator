import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct ForkPointTests {
    typealias B = TranscriptBuilderTests

    @Test func theLatestFinishedTurnsLastReplyIsTheForkPoint() {
        let conversation = Conversation(items: [
            B.user("u1", "one"), B.finished("m1", [.text("a")]), B.done,
            B.user("u2", "two"), B.finished("m2", [.text("b")]), B.finished("m3", [.text("c")]), B.done,
        ])
        let target = ForkPoint.latest(in: conversation, activity: AgentActivity())
        #expect(target?.messageID == "m3" && target?.forkable == true)
    }

    @Test func aRunningTurnFallsBackToTheEarlierTurnsReply() {
        let conversation = Conversation(items: [
            B.user("u1", "one"), B.finished("m1", [.text("a")]), B.done,
            B.user("u2", "two"), B.finished("m2", [.text("b")]),
        ])
        #expect(ForkPoint.latest(in: conversation, activity: AgentActivity(isTurnActive: true))?.messageID == "m1")
    }

    @Test func noReplyYetMeansNoForkPoint() {
        #expect(ForkPoint.latest(in: Conversation(), activity: AgentActivity()) == nil)
        let promptOnly = Conversation(items: [B.user("u1", "one")])
        #expect(ForkPoint.latest(in: promptOnly, activity: AgentActivity(isTurnActive: true)) == nil)
    }

    private static let session = Session(
        id: SessionID(host: HostID(rawValue: "h"), local: "s"), projectID: ProjectID(host: HostID(rawValue: "h"), local: "p"), name: "n",
        workspace: .root, status: .idle, agents: [], createdAt: .now, lastActivityAt: .now)
    private static let conversation = Conversation(items: [B.user("u1", "one"), B.finished("m1", [.text("a")]), B.done])

    @Test func aTerminalHandOffOffersNoFork() {
        var agent = Agent(id: AgentID(host: HostID(rawValue: "h"), local: "a"), conversationID: nil, previousConversationIDs: [])
        agent.mode = .terminal
        #expect(ForkPoint.request(session: Self.session, agent: agent, conversation: Self.conversation, provider: nil) == nil)
    }

    @Test func aRenderedConversationForksAtItsLatestReply() {
        let agent = Agent(id: AgentID(host: HostID(rawValue: "h"), local: "a"), conversationID: nil, previousConversationIDs: [])
        let request = ForkPoint.request(session: Self.session, agent: agent, conversation: Self.conversation, provider: nil)
        #expect(request?.messageID == "m1" && request?.id == "m1" && request?.agentID == agent.id)
    }

    @Test func aToolOnlyReplyIsNoForkPoint() {
        let use = ToolUse(id: "tu", name: "Bash", input: .object([:]))
        let conversation = Conversation(items: [B.user("u1", "one"), B.finished("m1", [.toolUse(use)]), B.done])
        #expect(ForkPoint.latest(in: conversation, activity: AgentActivity()) == nil)
    }
}
