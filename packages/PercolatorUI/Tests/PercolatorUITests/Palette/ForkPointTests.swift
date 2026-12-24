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

    @Test func aConversationForksAtItsLatestReply() {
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

/// Which agent Fork Session… forks without a click on a reply (#917, #1084): the focused one, else the default one.
@Suite(.timeLimit(.minutes(1))) struct ForkPointAgentTests {
    private static let host = HostID(rawValue: "h")
    private static let first = Agent(id: AgentID(host: host, local: "a1"), conversationID: nil, previousConversationIDs: [])
    private static let second = Agent(id: AgentID(host: host, local: "a2"), conversationID: nil, previousConversationIDs: [])
    private static func session(_ agents: [Agent]) -> Session {
        Session(
            id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "n", workspace: .root,
            status: .idle, agents: agents, createdAt: .now, lastActivityAt: .now)
    }

    @Test func theFocusedAgentForks() {
        #expect(ForkPoint.agent(of: Self.session([Self.first, Self.second]), focus: .agent(Self.second.id))?.id == Self.second.id)
    }

    @Test func withoutAFocusedAgentTheDefaultOneForks() {
        let session = Self.session([Self.first, Self.second])
        #expect(ForkPoint.agent(of: session, focus: nil)?.id == Self.first.id)
        #expect(ForkPoint.agent(of: session, focus: .diff)?.id == Self.first.id, "a focused tab that isn't an agent")
        let gone = AgentID(host: Self.host, local: "gone")
        #expect(ForkPoint.agent(of: session, focus: .agent(gone))?.id == Self.first.id, "a focus on an agent no longer there")
        var prompted = Self.second
        prompted.promptedAt = .now
        #expect(ForkPoint.agent(of: Self.session([Self.first, prompted]), focus: nil)?.id == Self.second.id, "the one last prompted")
    }

    /// The row menu's cheap check (#1084): no transcript is built, only the provider and a conversation to fork.
    @Test func forkIsOfferedForAForkingProviderWithAConversation() {
        let started = Agent(id: AgentID(host: Self.host, local: "a3"), conversationID: "c1", previousConversationIDs: [])
        let forks = ProviderInfo(id: ProviderID("claude"), displayName: "Claude", available: true, fork: true)
        let noFork = ProviderInfo(id: ProviderID("codex"), displayName: "Codex", available: true, fork: false)
        #expect(ForkPoint.mayFork(started, provider: forks))
        #expect(!ForkPoint.mayFork(started, provider: noFork))
        #expect(!ForkPoint.mayFork(Self.first, provider: forks), "no conversation yet")
    }

    @Test func aSessionWithoutAgentsHasNone() {
        #expect(ForkPoint.agent(of: Self.session([]), focus: nil) == nil)
    }
}
