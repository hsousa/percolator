import Foundation
import PercolatorClient
import PercolatorProtocol

/// Whether closing a tab asks first, and what the question says (ADR 0056). Pure, so the rules are tested.
///
/// Closing an agent's tab closes the agent. One that works asks (a turn, one waiting on the person, or background tasks), as
/// closing stops that work; so does a browser or simulator tab with unsent notes, which go with it (#1646, #1648). Every
/// other tab closes at once.
public struct TabCloseConfirmation: Equatable, Sendable, Identifiable {
    public let surface: Surface
    public let sessionID: SessionID
    /// The agent's own name (nil when its session has no other to tell it from), the page's, or the simulator tab's.
    public let name: String?
    /// How many unsent notes the tab holds; 0: the question is about an agent.
    let unsentNotes: Int

    public var id: String { surface.id }

    /// Nil when `surface` closes at once.
    public init?(closing surface: Surface, in session: Session) {
        let noted: (tab: any NotedTab, name: String)? = switch surface {
        case .browser(let id): session.browserTabs?.first { $0.id == id }.map { ($0, TabPresentation.browserTitle($0)) }
        case .simulator(let id):
            session.simulatorTabs?.first { $0.id == id }.map { ($0, TabPresentation(surface: surface, session: session, providers: []).title) }
        default: nil
        }
        if let noted {
            guard let count = noted.tab.noteCount, count > 0 else { return nil }
            self.init(surface: surface, sessionID: session.id, name: noted.name, unsentNotes: count)
            return
        }
        guard case .agent(let id) = surface, let agent = session.agents.first(where: { $0.id == id }),
              AgentActivity(agent: id, in: session).isTurnActive || (agent.runningTasks ?? 0) > 0 else { return nil }
        self.init(stopping: id, in: session)
    }

    /// The daemon says `agent` works (`workRunning`), whatever this client's copy says.
    public init(stopping agent: AgentID, in session: Session) {
        self.init(surface: .agent(agent), sessionID: session.id, name: session.name(of: agent), unsentNotes: 0)
    }

    private init(surface: Surface, sessionID: SessionID, name: String?, unsentNotes: Int) {
        self.surface = surface
        self.sessionID = sessionID
        self.name = name
        self.unsentNotes = unsentNotes
    }

    public var title: String {
        name.map { String(localized: "Close “\($0)”?", bundle: #bundle) } ?? String(localized: "Close the agent?", bundle: #bundle)
    }

    public var message: String {
        if unsentNotes > 0 {
            return unsentNotes == 1
                ? String(localized: "The tab has a note you haven’t sent. Closing the tab deletes it.", bundle: #bundle)
                : String(localized: "The tab has \(unsentNotes) notes you haven’t sent. Closing the tab deletes them.", bundle: #bundle)
        }
        return String(localized: "The agent is still working. Closing it stops its turn and its background tasks. Its conversation is kept.", bundle: #bundle)
    }

    public var confirmLabel: String {
        unsentNotes > 0 ? String(localized: "Delete Notes and Close", bundle: #bundle) : String(localized: "Stop and Close", bundle: #bundle)
    }
}
