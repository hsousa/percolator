import Foundation
import PercolatorClient
import PercolatorProtocol

/// Whether closing a tab asks first, and what the question says. Pure, so the rules are tested.
///
/// An agent tab asks (the daemon keeps the agent and its turn running): always where nothing opens it again (iOS), only
/// while the agent works where Reopen Closed Tab does (the Mac, #1535). Every other tab closes at once.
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
    /// The window can open the tab again (Reopen Closed Tab, #1535).
    public let canReopen: Bool

    public var id: String { surface.id }

    /// `canReopen` (the Mac, #1535): an idle agent's tab closes without asking.
    public init?(closing surface: Surface, in session: Session, canReopen: Bool = false) {
        guard case .agent(let agent) = surface, session.agents.contains(where: { $0.id == agent }) else { return nil }
        kind = AgentActivity(agent: agent, in: session).isTurnActive ? .workingAgent : .agent
        if canReopen, kind == .agent { return nil }
        self.canReopen = canReopen
        self.surface = surface
        sessionID = session.id
    }

    public var title: String { String(localized: "Close the agent's tab?", bundle: #bundle) }

    public var message: String {
        switch kind {
        case .workingAgent where canReopen:
            String(localized: "The agent is working and keeps working. Reopen Closed Tab brings its tab back.", bundle: #bundle)
        case .workingAgent:
            String(localized: "The agent is working and keeps working, but its tab can't be opened again yet.", bundle: #bundle)
        case .agent:
            String(localized: "The agent keeps its conversation, but its tab can't be opened again yet.", bundle: #bundle)
        }
    }

    public var confirmLabel: String { String(localized: "Close Tab", bundle: #bundle) }
}
