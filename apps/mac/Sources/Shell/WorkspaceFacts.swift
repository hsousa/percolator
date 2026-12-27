import PercolatorClient
import PercolatorProtocol
import PercolatorUI

/// What the workspace and its tab bars show of a session (#634): layout, titles, each tab's presentation. Equal for
/// sessions that differ only in what they don't show (an agent's context usage, git, activity times), so an upsert of
/// that kind lets SwiftUI skip the workspace and its tab bars. Actions read the session from the store when they run.
struct WorkspaceFacts: Equatable {
    /// One tab of a tab bar, as `TabItem` draws it.
    struct Tab: Equatable {
        let surface: Surface
        let presentation: TabPresentation
        /// The regions the context menu's Move items offer (`TabMoveMenu.items`).
        let moveTargets: [LayoutRegion]
    }

    let sessionID: SessionID
    let projectID: ProjectID
    let layout: SessionLayout
    /// The window's title and subtitle: the session, then `<project> · <branch>` (read by accessibility, not drawn); a
    /// workspace's: the project, then "Project".
    let title: String
    let subtitle: String
    /// The worktree's branch, drawn under the toolbar title (#1511); nil for a root session or a detached HEAD.
    let branch: String?
    /// The project's mark, as its sidebar tile draws it (#1511): leads the toolbar title.
    let projectIcon: PercolatorUI.ProjectIcon
    let projectTint: String?
    private let tabs: [LayoutRegion: [Tab]]

    /// `providers`: the host's, naming agent tabs.
    init(session: Session, projects: [Project], providers: [ProviderInfo]) {
        let project = projects.first { $0.id == session.projectID }
        let layout = session.effectiveLayout
        sessionID = session.id
        projectID = session.projectID
        self.layout = layout
        branch = SettingsModel.branch(of: session)
        projectIcon = PercolatorUI.ProjectIcon(resolved: project?.settings?.effectiveIcon)
        projectTint = ProjectTint.shown(project?.settings)
        if let project, session.isProjectWorkspace {
            (title, subtitle) = (project.name, String(localized: "Project"))
        } else if let project {
            let model = SettingsModel(session: session, project: project)
            (title, subtitle) = (model.title, model.subtitle)
        } else {
            (title, subtitle) = (session.name, "")
        }
        tabs = Dictionary(uniqueKeysWithValues: LayoutRegion.allCases.map { region in
            (region, layout.surfaces(in: region).map { surface in
                Tab(
                    surface: surface, presentation: TabPresentation(surface: surface, session: session, providers: providers),
                    moveTargets: TabMoveMenu.items(surface: surface, in: layout)
                )
            })
        })
    }

    /// `region`'s tabs, in the layout's order.
    func tabs(in region: LayoutRegion) -> [Tab] { tabs[region] ?? [] }
}
