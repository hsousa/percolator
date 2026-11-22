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

/// What opening a one-per-session tab (Tasks, Diff, Files, Settings, Home) needs from the daemon. Pure, so it is tested.
enum TabOpening {
    /// Nothing when the tab is open and visible; reveal its region when that is collapsed (an open tab stays where the
    /// person put it); open it otherwise in `SessionLayout.openingRegion` (#666: Tasks, Diff, Files side, shown; Settings
    /// and Home main, Home first where the daemon's default layout puts it; anything else last).
    static func ops(for surface: Surface, in layout: SessionLayout) -> [LayoutOp] {
        let region = layout.openingRegion(for: surface)
        let reveal: [LayoutOp] = layout.isCollapsed(region) ? [.setCollapsed(region, false)] : []
        guard layout.region(of: surface) != nil else {
            return [.openTab(surface, in: region, at: surface == .home ? 0 : nil)] + reveal
        }
        return reveal
    }
}

/// The Tasks tab's Add menu item.
enum TasksOpening {
    /// The Add menu item: how many tasks run, when any.
    static func menuTitle(running: Int) -> String {
        running > 0 ? String(localized: "Background Tasks (\(running) running)") : String(localized: "Background Tasks")
    }
}

extension DaemonStore {
    /// The Tasks tab is offered for `agent` (toolbar Add, Session > Show Tasks, the palette): its provider has background
    /// tasks, or isn't reported yet (no flash of a missing entry).
    func offersTasks(for agent: AgentID) -> Bool {
        guard let provider = provider(ofAgent: agent) else { return true }
        return TasksGating.isEnabled(provider: providerInfo(for: provider))
    }
}
