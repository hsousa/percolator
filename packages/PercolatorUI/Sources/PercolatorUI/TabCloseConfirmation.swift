import Foundation
import PercolatorClient
import PercolatorProtocol

/// Whether closing a tab asks first, and what the question says (ADR 0056). Pure, so the rules are tested.
///
/// Closing an agent's tab closes the agent. Only one that works asks (a turn, one waiting on the person, or background
/// tasks), as closing stops that work; every other tab closes at once.
public struct TabCloseConfirmation: Equatable, Sendable, Identifiable {
    public let surface: Surface
    public let sessionID: SessionID
    /// The agent's own name; nil when its session has no other to tell it from.
    public let name: String?

    public var id: String { surface.id }

    /// Nil when `surface` closes at once.
    public init?(closing surface: Surface, in session: Session) {
        guard case .agent(let id) = surface, let agent = session.agents.first(where: { $0.id == id }),
              AgentActivity(agent: id, in: session).isTurnActive || (agent.runningTasks ?? 0) > 0 else { return nil }
        self.init(stopping: id, in: session)
    }

    /// The daemon says `agent` works (`workRunning`), whatever this client's copy says.
    public init(stopping agent: AgentID, in session: Session) {
        surface = .agent(agent)
        sessionID = session.id
        name = session.name(of: agent)
    }

    public var title: String {
        name.map { String(localized: "Close “\($0)”?", bundle: #bundle) } ?? String(localized: "Close the agent?", bundle: #bundle)
    }

    public var message: String {
        String(localized: "The agent is still working. Closing it stops its turn and its background tasks. Its conversation is kept.", bundle: #bundle)
    }

    public var confirmLabel: String { String(localized: "Stop and Close", bundle: #bundle) }
}
