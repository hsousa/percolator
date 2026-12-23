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

    static func agent(conversation: String? = nil, previous: [String] = []) -> Agent {
        Agent(id: AgentID(host: host, local: "a"), conversationID: conversation, previousConversationIDs: previous, provider: .claude)
    }

    private func offer(_ agent: Agent, providers: [ProviderInfo] = [claude, codex, other]) -> ProviderSwitchOffer {
        ProviderSwitchOffer.offer(for: agent, providers: providers)
    }

    @Test func anUnstartedAgentSwitchesInPlaceToTheAvailableOthers() {
        #expect(offer(Self.agent()) == .inPlace([Self.codex]))
        #expect(offer(Self.agent()).targets == [Self.codex])
    }

    /// #893: any started conversation is locked (no home clears to switch).
    @Test func aStartedSessionIsLocked() {
        #expect(offer(Self.agent(conversation: "c")) == .locked)
        #expect(offer(Self.agent(previous: ["old"])) == .locked)
        #expect(ProviderSwitchOffer.locked.targets.isEmpty)
    }

    @Test func nothingToSwitchToIsNone() {
        #expect(offer(Self.agent(), providers: [Self.claude, Self.other]) == .none)
    }
}
