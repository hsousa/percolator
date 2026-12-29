import PercolatorProtocol

extension Session {
    /// The agents whose tabs a window with `selection` shows: the selected tab of each region that isn't collapsed. What
    /// the person is looking at, so what is read (ADR 0056); an agent behind another tab stays news.
    public func shownAgents(selection: SurfaceSelection) -> Set<AgentID> {
        Set(shownSurfaces(selection: selection).compactMap { if case .agent(let id) = $0 { id } else { nil } })
    }

    /// The panel tabs a window with `selection` shows (`DaemonStore.setVisiblePanelTabs`).
    public func shownPanelTabs(selection: SurfaceSelection) -> Set<PanelTabID> {
        Set(shownSurfaces(selection: selection).compactMap { if case .panel(let id) = $0 { id } else { nil } })
    }

    private func shownSurfaces(selection: SurfaceSelection) -> [Surface] {
        let layout = effectiveLayout
        return LayoutRegion.allCases.compactMap { layout.isCollapsed($0) ? nil : selection[$0] }
    }
}
