import PercolatorProtocol

// MARK: Spaces (#1579, ADR 0060): which one a window shows, and what it last selected in each. `layout` is the shown
// host's (`DaemonStore.sidebar`), `project` a session's project in that store.

extension ClientSceneState {
    private var spaceHostKey: String { (selectedHost ?? .local).rawValue }

    private func spaceKey(_ id: SpaceID) -> String { groupKeyPrefix + id.description }

    /// The space the shown host's sidebar lists (what `SidebarModel` takes): the window's while it exists, else the first.
    /// Nil only for a daemon without spaces.
    public func shownSpace(in layout: SidebarLayout) -> SpaceID? {
        if let stored = shownSpaces[spaceHostKey], layout.spaces.contains(where: { $0.id == stored }) { return stored }
        return layout.spaces.first?.id
    }

    /// The space `step` places after the shown one (-1: before), as the strip orders them (#1581); nil past an end.
    public func adjacentSpace(_ step: Int, in layout: SidebarLayout) -> SpaceID? {
        let order = layout.spaces.map(\.id)
        guard let from = shownSpace(in: layout).flatMap(order.firstIndex(of:)), order.indices.contains(from + step) else { return nil }
        return order[from + step]
    }

    /// Where a project added to `group` (nil: to none) goes: its group's space, so that it never lands in another first,
    /// else the shown one. Nil: a daemon without spaces.
    public func spaceForNewProject(in group: GroupID?, layout: SidebarLayout) -> SpaceID? {
        let entry = layout.entries.first { if case .group(let entry) = $0 { entry.id == group } else { false } }
        return entry.flatMap(layout.space(of:)) ?? shownSpace(in: layout)
    }

    /// The group a project added from `group`'s menu joins: that one, unless the person chose another space (joining would
    /// move the project back to the group's, #1725) or the group is gone.
    public static func groupForNewProject(_ group: GroupID?, space: SpaceID?, layout: SidebarLayout) -> GroupID? {
        let entry = layout.entries.first { if case .group(let entry) = $0 { entry.id == group } else { false } }
        guard let entry else { return nil }
        return space == nil || layout.space(of: entry) == space ? group : nil
    }

    /// Shows the selected session's or project's space and remembers it as that space's last selection: after every change
    /// of selection, however it came about, and when the selected session first appears in the mirror. Without a selection,
    /// or for one the layout doesn't have yet, nothing changes.
    public mutating func showSpaceOfSelection(in layout: SidebarLayout, project: (SessionID) -> ProjectID?) {
        guard let selection, let space = Self.space(of: selection, in: layout, project: project) else { return }
        shownSpaces[spaceHostKey] = space
        spaceSelections[spaceKey(space)] = selection
    }

    /// Shows space `id` (the person picked it) with what was last selected in it; nothing is selected when that is gone, is
    /// in another space now, or there was none. A selection already in it stays; an unknown space is ignored.
    /// `restoring: false` (a compact width, where a selection covers the list) selects nothing and keeps what it remembers.
    public mutating func showSpace(
        _ id: SpaceID, in layout: SidebarLayout, restoring: Bool = true, project: (SessionID) -> ProjectID?,
        isLive: (SceneSelection) -> Bool
    ) {
        guard layout.spaces.contains(where: { $0.id == id }) else { return }
        let wasShown = shownSpace(in: layout) == id
        shownSpaces[spaceHostKey] = id
        if let selection, Self.space(of: selection, in: layout, project: project) == id {
            spaceSelections[spaceKey(id)] = selection
            return
        }
        guard restoring else { return selection = nil }
        guard !wasShown else { return }
        selection = spaceSelections[spaceKey(id)].flatMap { last in
            isLive(last) && Self.space(of: last, in: layout, project: project) == id ? last : nil
        }
    }

    /// The shown host's `layout` replaced `old` (nil: the first one since connecting). The selection's space is shown, so
    /// the sidebar lists what is open also after its project moved. Without one, a shown space that was deleted gives way
    /// to the one its projects moved to, else its neighbour, else the first. Gone spaces' last selections are dropped. A
    /// layout without spaces (an older daemon) changes nothing.
    public func reconciled(
        withSpacesOf layout: SidebarLayout, was old: SidebarLayout?, project: (SessionID) -> ProjectID?
    ) -> ClientSceneState {
        guard !layout.spaces.isEmpty else { return self }
        var result = self
        let live = Set(layout.spaces.map(\.id))
        // A window that never picked one showed the first: another moved before it doesn't switch the window.
        if let shown = shownSpaces[spaceHostKey] ?? old?.spaces.first?.id {
            result.shownSpaces[spaceHostKey] = live.contains(shown) ? shown : Self.destination(of: shown, from: old, to: layout)
                ?? Self.neighbour(of: shown, in: old, among: live)
        }
        let prefix = groupKeyPrefix
        let kept = Set(live.map(spaceKey))
        result.spaceSelections = spaceSelections.filter { !$0.key.hasPrefix(prefix) || kept.contains($0.key) }
        result.showSpaceOfSelection(in: layout, project: project)
        return result
    }

    private static func space(of selection: SceneSelection, in layout: SidebarLayout, project: (SessionID) -> ProjectID?) -> SpaceID? {
        switch selection {
        case .session(let id): project(id).flatMap(layout.space(containing:))
        case .project(let id): layout.space(containing: id)
        }
    }

    /// Where the entries of the deleted `space` are now: its first one that is still there says.
    private static func destination(of space: SpaceID, from old: SidebarLayout?, to layout: SidebarLayout) -> SpaceID? {
        for entry in old?.entries(in: space) ?? [] {
            let now = layout.entries.first {
                switch ($0, entry) {
                case (.project(let lhs), .project(let rhs)): lhs == rhs
                case (.group(let lhs), .group(let rhs)): lhs.id == rhs.id
                default: false
                }
            }
            if let now { return layout.space(of: now) }
        }
        return nil
    }

    /// The nearest space before `space` that is still there.
    private static func neighbour(of space: SpaceID, in old: SidebarLayout?, among live: Set<SpaceID>) -> SpaceID? {
        old?.spaces.prefix { $0.id != space }.last { live.contains($0.id) }?.id
    }
}
