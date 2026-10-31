import Foundation
import PercolatorClient
import PercolatorProtocol

/// Whether closing a tab asks first, and what the question says. Pure, so the rules are tested.
///
/// An agent tab always asks: nothing opens it again yet, so a mis-click loses the agent's view until the session is
/// recreated (the daemon keeps the agent and its turn running). The terminal of a hand-off asks too: closing it ends
/// the Claude session running there. Diff and shell terminal tabs close at once.
public struct TabCloseConfirmation: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable {
        /// An agent tab while its turn runs (or waits on the person).
        case workingAgent
        /// An idle agent tab, or one whose conversation runs in a hand-off terminal.
        case agent
        /// The terminal an agent was handed off to.
        case handoffTerminal
    }

    public let surface: Surface
    public let sessionID: SessionID
    public let kind: Kind

    public var id: String { surface.id }

    public init?(closing surface: Surface, in session: Session) {
        switch surface {
        case .agent(let agent):
            guard session.agents.contains(where: { $0.id == agent }) else { return nil }
            kind = AgentActivity(agent: agent, in: session).isTurnActive ? .workingAgent : .agent
        case .terminal(let terminal):
            guard let agent = session.terminals.first(where: { $0.id == terminal })?.agentID,
                  session.agents.first(where: { $0.id == agent })?.mode == .terminal else { return nil }
            kind = .handoffTerminal
        case .diff, .settings, .tasks, .unknown:
            return nil
        }
        self.surface = surface
        sessionID = session.id
    }

    public var title: String {
        switch kind {
        case .workingAgent, .agent: String(localized: "Close the agent's tab?", bundle: #bundle)
        case .handoffTerminal: String(localized: "Close the agent's terminal?", bundle: #bundle)
        }
    }

    public var message: String {
        switch kind {
        case .workingAgent:
            String(localized: "The agent is working and keeps working, but its tab can't be opened again yet.", bundle: #bundle)
        case .agent:
            String(localized: "The agent keeps its conversation, but its tab can't be opened again yet.", bundle: #bundle)
        case .handoffTerminal:
            String(localized: "This ends the Claude session running in the terminal. The conversation goes back to the agent's tab.", bundle: #bundle)
        }
    }

    public var confirmLabel: String {
        switch kind {
        case .workingAgent, .agent: String(localized: "Close Tab", bundle: #bundle)
        case .handoffTerminal: String(localized: "Close Terminal", bundle: #bundle)
        }
    }
}
