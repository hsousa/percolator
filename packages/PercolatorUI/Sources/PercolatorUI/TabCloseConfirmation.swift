import Foundation
import PercolatorClient
import PercolatorProtocol

/// Whether closing a tab asks first, and what the question says. Pure, so the rules are tested.
///
/// An agent tab always asks: nothing opens it again yet, so a mis-click loses the agent's view until the session is
/// recreated (the daemon keeps the agent and its turn running). Diff and terminal tabs close at once.
public struct TabCloseConfirmation: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable {
        /// An agent tab while its turn runs (or waits on the person).
        case workingAgent
        /// An idle agent tab.
        case agent
    }

    public let surface: Surface
    public let sessionID: SessionID
    public let kind: Kind

    public var id: String { surface.id }

    public init?(closing surface: Surface, in session: Session) {
        guard case .agent(let agent) = surface, session.agents.contains(where: { $0.id == agent }) else { return nil }
        kind = AgentActivity(agent: agent, in: session).isTurnActive ? .workingAgent : .agent
        self.surface = surface
        sessionID = session.id
    }

    public var title: String { String(localized: "Close the agent's tab?", bundle: #bundle) }

    public var message: String {
        switch kind {
        case .workingAgent:
            String(localized: "The agent is working and keeps working, but its tab can't be opened again yet.", bundle: #bundle)
        case .agent:
            String(localized: "The agent keeps its conversation, but its tab can't be opened again yet.", bundle: #bundle)
        }
    }

    public var confirmLabel: String { String(localized: "Close Tab", bundle: #bundle) }
}
