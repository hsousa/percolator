import PercolatorProtocol

/// What opening a one-per-session tab (Tasks, Diff, Files, Settings, Home) needs from the daemon. Pure, so it is tested.
enum TabOpening {
    /// Nothing when the tab is open and visible; reveal its region when that is collapsed (an open tab stays where the
    /// person put it); open it otherwise in `SessionLayout.openingRegion` (#666: Tasks, Diff, Files side, shown; Settings
    /// main; anything else last).
    static func ops(for surface: Surface, in layout: SessionLayout) -> [LayoutOp] {
        let region = layout.openingRegion(for: surface)
        let reveal: [LayoutOp] = layout.isCollapsed(region) ? [.setCollapsed(region, false)] : []
        guard layout.region(of: surface) != nil else {
            return [.openTab(surface, in: region, at: nil)] + reveal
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
