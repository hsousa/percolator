import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// Which host, session and agents each window (Mac) or scene (iOS) is showing. Keyed by host: equal session ids on two hosts are
/// different sessions. The Mac app keeps one for the active window (notification controllers, observed: each re-sends
/// its store's filter when its host's set changes) and one for on-screen windows; iOS one for its foreground scenes
/// (`session.visible`, #728).
@MainActor @Observable
public final class ViewingWindows {
    private var shownByWindow: [UUID: Shown] = [:]

    private struct Shown: Equatable {
        let session: HostSession
        /// nil: every agent of it.
        let agents: Set<AgentID>?
        let panelTabs: Set<PanelTabID>
    }

    public init() {}

    public var all: Set<HostSession> { Set(shownByWindow.values.map(\.session)) }

    /// What windows show on `host`.
    public func sessions(on host: HostRef) -> Set<SessionID> {
        Set(shownByWindow.values.filter { $0.session.host == host }.map(\.session.session))
    }

    /// The panel tabs windows show on `host`: only these refresh on time (#1418).
    public func panelTabs(on host: HostRef) -> Set<PanelTabID> {
        shownByWindow.values.filter { $0.session.host == host }.reduce(into: []) { $0.formUnion($1.panelTabs) }
    }

    /// Gives `store`, `host`'s, the sessions and panel tabs windows show on it (`session.visible`).
    public func report(to store: DaemonStore, on host: HostRef) {
        store.setVisibleSessions(sessions(on: host))
        store.setVisiblePanelTabs(panelTabs(on: host))
    }

    /// What windows show on `host`, down to the agents whose tabs are on screen.
    public func viewed(on host: HostRef) -> ViewedAgents {
        shownByWindow.values.filter { $0.session.host == host }.reduce(ViewedAgents(sessions: [], agents: [])) { all, shown in
            ViewedAgents(
                sessions: all.sessions.union([shown.session.session]),
                agents: all.agents.flatMap { known in shown.agents.map(known.union) })
        }
    }

    /// `shown` nil: the window shows nothing (any more), or is gone. `agents`: whose tabs it shows (nil: every agent).
    public func set(_ window: UUID, _ shown: HostSession?, agents: Set<AgentID>? = nil, panelTabs: Set<PanelTabID> = []) {
        shownByWindow[window] = shown.map { Shown(session: $0, agents: agents, panelTabs: panelTabs) }
    }
}
