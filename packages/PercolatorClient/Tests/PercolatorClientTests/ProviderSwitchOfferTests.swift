import Foundation
import PercolatorProtocol
import Testing

@testable import PercolatorClient

/// The banner's Switch offer mirrors `agent.setProvider`'s rules (#457).
@Suite(.timeLimit(.minutes(1))) struct ProviderSwitchOfferTests {
    static let host = HostID(rawValue: "h")
    static let claude = ProviderInfo(id: .claude, displayName: "Claude", available: false)
    static let codex = ProviderInfo(id: .codex, displayName: "Codex", available: true)
    static let other = ProviderInfo(id: "other", displayName: "Other", available: false)

    static func agent(conversation: String? = nil, previous: [String] = [], mode: AgentMode = .rendered, local: String = "a") -> Agent {
        Agent(id: AgentID(host: host, local: local), conversationID: conversation, previousConversationIDs: previous, mode: mode, provider: .claude)
    }

    static func session(_ agents: [Agent]) -> Session {
        let created = Date(timeIntervalSince1970: 0)
        return Session(
            id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "n", workspace: .root,
            status: .idle, agents: agents, terminals: [], createdAt: created, lastActivityAt: created)
    }

    private func offer(_ agent: Agent, home: Bool = false, providers: [ProviderInfo] = [claude, codex, other], session: Session? = nil) -> ProviderSwitchOffer {
        ProviderSwitchOffer.offer(for: agent, in: session ?? Self.session([agent]), isHome: home, providers: providers)
    }

    @Test func anUnstartedAgentSwitchesInPlaceToTheAvailableOthers() {
        #expect(offer(Self.agent()) == .inPlace([Self.codex]))
        #expect(offer(Self.agent(), home: true) == .inPlace([Self.codex]))
        #expect(offer(Self.agent()).targets == [Self.codex])
    }

    @Test func aStartedHomeClearsAndAStartedSessionIsLocked() {
        #expect(offer(Self.agent(conversation: "c"), home: true) == .clearing([Self.codex]))
        #expect(offer(Self.agent(previous: ["old"]), home: true) == .clearing([Self.codex]))
        #expect(offer(Self.agent(conversation: "c")) == .locked)
        #expect(offer(Self.agent(previous: ["old"])) == .locked)
        #expect(ProviderSwitchOffer.locked.targets.isEmpty)
    }

    @Test func nothingToSwitchToOrNoWayToSwitchIsNone() {
        #expect(offer(Self.agent(), providers: [Self.claude, Self.other]) == .none)
        #expect(offer(Self.agent(conversation: "c"), home: true, providers: [Self.claude]) == .none)
        #expect(offer(Self.agent(mode: .terminal)) == .none)
        let two = Self.session([Self.agent(), Self.agent(local: "b")])
        #expect(offer(Self.agent(), session: two) == .none)
    }
}
