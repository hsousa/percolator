import PercolatorClient
import PercolatorProtocol
import PercolatorUI

/// What the workspace and its tab strips show of a session (#634): layout, titles, each tab's presentation. Equal for
/// sessions that differ only in what they don't show (an agent's context usage, git, activity times), so an upsert of
/// that kind lets SwiftUI skip the workspace and its strips. Actions read the session from the store when they run.
struct WorkspaceFacts: Equatable {
    /// One tab of a strip, as `TabItem` draws it.
    struct Tab: Equatable {
        let surface: Surface
        let presentation: TabPresentation
        let isCloseable: Bool
        /// The regions the context menu's Move items offer (`TabMoveMenu.items`).
        let moveTargets: [LayoutRegion]
    }

    let sessionID: SessionID
    let projectID: ProjectID
    let layout: SessionLayout
    /// The session is its project's home.
    let isHome: Bool
    /// The window's title and subtitle: the home reads `<project> – Home`, another session `<session> – <project>`.
    let title: String
    let subtitle: String
    /// The session's agents, in order (the Add menu's Tasks target).
    let agents: [AgentID]
    private let tabs: [LayoutRegion: [Tab]]

    init(session: Session, projects: [Project]) {
        let project = projects.first { $0.id == session.projectID }
        let isHome = SettingsModel.isHome(session, in: projects)
        let layout = session.effectiveLayout
        sessionID = session.id
        projectID = session.projectID
        self.layout = layout
        self.isHome = isHome
        if let project {
            let model = SettingsModel(session: session, project: project)
            (title, subtitle) = (model.title, model.subtitle)
        } else {
            (title, subtitle) = (session.name, "")
        }
        agents = session.agents.map(\.id)
        tabs = Dictionary(uniqueKeysWithValues: LayoutRegion.allCases.map { region in
            (region, layout.surfaces(in: region).map { surface in
                Tab(
                    surface: surface, presentation: TabPresentation(surface: surface, session: session),
                    isCloseable: session.canClose(surface, isHome: isHome),
                    moveTargets: TabMoveMenu.items(surface: surface, in: layout, isHomeSession: isHome)
                )
            })
        })
    }

    /// `region`'s tabs, in the layout's order.
    func tabs(in region: LayoutRegion) -> [Tab] { tabs[region] ?? [] }

    /// The agent the Add menu's Background Tasks item acts on (`Session.tasksAgent(of:selection:)`).
    func tasksAgent(selection: SurfaceSelection) -> AgentID? { Session.tasksAgent(of: agents, selection: selection) }
}
