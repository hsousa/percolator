import PercolatorClient
import PercolatorProtocol

/// The project menu's Move to Group submenu (#304): every group by name (the current one checked: choosing it does
/// nothing), New Group…, and Remove from Group while the project is in one. Pure.
///
/// Indices under a non-manual project sort: `layout` is the daemon's effective layout while ops index the manual order.
/// Alphabetical only refills project slots and keeps every group entry (and each group's member count) where the manual
/// order has it, so a group's top-level index and a group's end are the same in both: both ops here are exact.
public struct MoveToGroupMenu: Equatable {
    public struct Item: Equatable, Identifiable {
        public let id: GroupID
        public let name: String
        public let isCurrent: Bool
    }

    public let items: [Item]
    /// The project's group, nil when it is top level (then Remove from Group isn't offered).
    public let current: GroupID?

    public init(project: ProjectID, layout: SidebarLayout) {
        var items: [Item] = []
        var current: GroupID?
        for entry in layout.entries {
            guard case .group(let group) = entry else { continue }
            let isCurrent = current == nil && group.projectIDs.contains(project)
            if isCurrent { current = group.id }
            items.append(Item(id: group.id, name: group.name, isCurrent: isCurrent))
        }
        self.items = items
        self.current = current
    }

    public var offersRemove: Bool { current != nil }

    /// The ops for choosing group `group`: appended to it; [] for its current group (the checked item: clicking it
    /// unchecks the Toggle, which must not reorder the project inside its group).
    public static func ops(moving project: ProjectID, to group: GroupID, in layout: SidebarLayout) -> [SidebarOp] {
        guard MoveToGroupMenu(project: project, layout: layout).current != group else { return [] }
        return SidebarReorder.ops(moveProject: project, toGroup: group, beforeInGroup: nil, in: layout)
    }

    /// The ops for Remove from Group: the project becomes a top-level entry right after its group.
    public static func opsRemoving(_ project: ProjectID, in layout: SidebarLayout) -> [SidebarOp] {
        guard let index = layout.entries.firstIndex(where: { entry in
            if case .group(let group) = entry { group.projectIDs.contains(project) } else { false }
        }) else { return [] }
        let after = index + 1 < layout.entries.count ? layout.entries[index + 1] : nil
        return SidebarReorder.ops(moveProject: project, toTopLevelBefore: after, in: layout)
    }
}

extension MoveToGroupMenu {
    /// The ops for a project just added from group `group`'s Add Project… (#509): appended to the group, also when the
    /// layout doesn't list the project yet (the add's answer can come before the `sidebar` event); [] once it is a
    /// member, or for a group that's gone.
    public static func opsAdding(_ project: ProjectID, to group: GroupID, in layout: SidebarLayout) -> [SidebarOp] {
        let listed = layout.entries.contains { entry in
            switch entry {
            case .project(let id): id == project
            case .group(let found): found.projectIDs.contains(project)
            }
        }
        if listed { return ops(moving: project, to: group, in: layout) }
        guard let members = layout.entries.lazy.compactMap({ entry -> [ProjectID]? in
            if case .group(let found) = entry, found.id == group { found.projectIDs } else { nil }
        }).first else { return [] }
        return [.moveProject(project, group: group, index: members.count)]
    }
}
