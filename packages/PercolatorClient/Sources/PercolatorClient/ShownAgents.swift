import PercolatorProtocol

extension Session {
    /// The agents whose tabs a window with `selection` shows: the selected tab of each region that isn't collapsed. What
    /// the person is looking at, so what is read (ADR 0056); an agent behind another tab stays news.
    public func shownAgents(selection: SurfaceSelection) -> Set<AgentID> {
        let layout = effectiveLayout
        return Set(LayoutRegion.allCases.compactMap { region in
            guard !layout.isCollapsed(region), case .agent(let id)? = selection[region] else { return nil }
            return id
        })
    }
}
