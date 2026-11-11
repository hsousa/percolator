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
    /// The agent's provider name, said in the hand-off terminal's message.
    public let providerName: String

    public var id: String { surface.id }

    /// `providerName` maps the agent's provider to its display name (the host's `ProviderInfo`); the default says Claude.
    public init?(
        closing surface: Surface, in session: Session, providerName nameFor: (ProviderID) -> String = { _ in ProviderDisplay.claudeName }
    ) {
        var name = ProviderDisplay.claudeName
        switch surface {
        case .agent(let agent):
            guard let found = session.agents.first(where: { $0.id == agent }) else { return nil }
            name = nameFor(found.resolvedProvider)
            kind = AgentActivity(agent: agent, in: session).isTurnActive ? .workingAgent : .agent
        case .terminal(let terminal):
            guard let agentID = session.terminals.first(where: { $0.id == terminal })?.agentID,
                  let agent = session.agents.first(where: { $0.id == agentID }), agent.mode == .terminal else { return nil }
            name = nameFor(agent.resolvedProvider)
            kind = .handoffTerminal
        case .home, .diff, .files, .settings, .tasks, .browser, .simulator, .preview, .unknown:
            return nil
        }
        self.surface = surface
        self.providerName = name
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
            String(localized: "This ends the \(providerName) session running in the terminal. The conversation goes back to the agent's tab.", bundle: #bundle)
        }
    }

    public var confirmLabel: String {
        switch kind {
        case .workingAgent, .agent: String(localized: "Close Tab", bundle: #bundle)
        case .handoffTerminal: String(localized: "Close Terminal", bundle: #bundle)
        }
    }
}
