import PercolatorClient
import PercolatorProtocol

extension Session {
    /// The agent the toolbar's Background Tasks item acts on, from the session's agent ids in order: the agent of the
    /// main region's selected agent or tasks tab, else the first.
    static func tasksAgent(of agents: [AgentID], selection: SurfaceSelection) -> AgentID? {
        let selected: AgentID? = switch selection.main {
        case .agent(let id)?, .tasks(let id)?: id
        default: nil
        }
        if let selected, agents.contains(selected) { return selected }
        return agents.first
    }
}

/// What opening the Tasks tab needs from the daemon. Pure, so it is tested.
enum TasksOpening {
    /// Nothing when the tab is open and visible; reveal its region when that is collapsed; open it in main otherwise
    /// (Home as main's first tab, where the daemon's default layout puts it; anything else last).
    static func ops(for surface: Surface, in layout: SessionLayout) -> [LayoutOp] {
        guard let region = layout.region(of: surface) else {
            return [.openTab(surface, in: .main, at: surface == .home ? 0 : nil)]
        }
        return layout.isCollapsed(region) ? [.setCollapsed(region, false)] : []
    }

    /// The Add menu item: how many tasks run, when any.
    static func menuTitle(running: Int) -> String {
        running > 0 ? String(localized: "Background Tasks (\(running) running)") : String(localized: "Background Tasks")
    }
}
