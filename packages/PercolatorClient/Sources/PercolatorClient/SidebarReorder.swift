import Foundation
import PercolatorProtocol

/// Turns a sidebar drop into `sidebar.apply` ops (#304). Pure. Indices are computed the way the daemon applies a move
/// (remove the item, then insert at the index in what remains), against `layout` as given (the mirror's, which is the
/// manual order while dragging is allowed: a non-manual sort disables dragging of that kind). A drop that leaves
/// everything where it was, or names an item the layout lacks, returns `[]`.
public enum SidebarReorder {
    /// Moves project `id` to the top level before `target`, a top-level entry (a loose project or a group header, matched by
    /// id; nil, or a target not at the top level = the end). Works from the top level or out of a group.
    public static func ops(moveProject id: ProjectID, toTopLevelBefore target: SidebarEntry?, in layout: SidebarLayout) -> [SidebarOp] {
        guard let from = position(of: id, in: layout) else { return [] }
        if let target, isSame(target, .project(id)) { return [] }
        let remaining = removing(project: id, from: layout.entries)
        let index = target.flatMap { target in remaining.firstIndex { isSame($0, target) } } ?? remaining.count
        guard from != Position(group: nil, index: index) else { return [] }
        return [.moveProject(id, group: nil, index: index)]
    }

    /// Moves project `id` into group `toGroup` before member `target` (nil, or a target not in that group = its end).
    public static func ops(moveProject id: ProjectID, toGroup: GroupID, beforeInGroup target: ProjectID?, in layout: SidebarLayout) -> [SidebarOp] {
        guard target != id, let from = position(of: id, in: layout) else { return [] }
        let remaining = removing(project: id, from: layout.entries)
        guard let group = group(toGroup, in: SidebarLayout(entries: remaining)) else { return [] }
        let index = target.flatMap { group.projectIDs.firstIndex(of: $0) } ?? group.projectIDs.count
        guard from != Position(group: toGroup, index: index) else { return [] }
        return [.moveProject(id, group: toGroup, index: index)]
    }

    /// Moves group `id` among the top-level entries, before `target`, a top-level entry (a loose project or another group's
    /// header, matched by id; nil, or a target not at the top level = the end).
    public static func ops(moveGroup id: GroupID, before target: SidebarEntry?, in layout: SidebarLayout) -> [SidebarOp] {
        guard let from = layout.entries.firstIndex(where: { isGroup($0, id) }) else { return [] }
        if let target, isGroup(target, id) { return [] }
        var remaining = layout.entries
        remaining.remove(at: from)
        let index = target.flatMap { target in remaining.firstIndex { isSame($0, target) } } ?? remaining.count
        return index == from ? [] : [.moveGroup(id, index: index)]
    }

    /// Moves session `id` within `project`'s order before `target` (nil, or a target not in the order = the end).
    public static func ops(moveSession id: SessionID, in project: ProjectID, before target: SessionID?, layout: SidebarLayout) -> [SidebarOp] {
        guard target != id, var order = layout.sessionOrder[project], let from = order.firstIndex(of: id) else { return [] }
        order.remove(at: from)
        let index = target.flatMap { order.firstIndex(of: $0) } ?? order.count
        return index == from ? [] : [.moveSession(project, id, index: index)]
    }

    /// Moves project `id` to the end of `space`'s top level (#1579), out of its group if it is in one.
    public static func ops(moveProject id: ProjectID, toSpace space: SpaceID, in layout: SidebarLayout) -> [SidebarOp] {
        guard let from = layout.space(containing: id), from != space, layout.spaces.contains(where: { $0.id == space }) else { return [] }
        return [.moveProject(id, group: nil, index: layout.entries(in: space).count, space: space)]
    }

    /// Moves group `id`, with its projects, to the end of `space` (#1579).
    public static func ops(moveGroup id: GroupID, toSpace space: SpaceID, in layout: SidebarLayout) -> [SidebarOp] {
        guard let entry = layout.entries.first(where: { isGroup($0, id) }), layout.space(of: entry) != space,
              layout.spaces.contains(where: { $0.id == space }) else { return [] }
        return [.moveGroup(id, index: layout.entries(in: space).count, space: space)]
    }

    /// Moves space `id` before `target` (nil, or a space that isn't there = the end) (#1579).
    public static func ops(moveSpace id: SpaceID, before target: SpaceID?, in layout: SidebarLayout) -> [SidebarOp] {
        var order = layout.spaces.map(\.id)
        guard target != id, let from = order.firstIndex(of: id) else { return [] }
        order.remove(at: from)
        let index = target.flatMap { order.firstIndex(of: $0) } ?? order.count
        return index == from ? [] : [.moveSpace(id, index: index)]
    }

    private struct Position: Equatable {
        var group: GroupID?
        var index: Int
    }

    /// Where project `id` sits (its container and index), the first occurrence like `SidebarLayout.effective`.
    private static func position(of id: ProjectID, in layout: SidebarLayout) -> Position? {
        for (offset, entry) in layout.entries.enumerated() {
            switch entry {
            case .project(let project) where project == id: return Position(group: nil, index: offset)
            case .group(let group):
                if let index = group.projectIDs.firstIndex(of: id) { return Position(group: group.id, index: index) }
            default: continue
            }
        }
        return nil
    }

    private static func group(_ id: GroupID, in layout: SidebarLayout) -> SidebarGroup? {
        for entry in layout.entries {
            if case .group(let group) = entry, group.id == id { return group }
        }
        return nil
    }

    /// Entries with project `id` taken out of the top level and every group.
    private static func removing(project id: ProjectID, from entries: [SidebarEntry]) -> [SidebarEntry] {
        entries.compactMap { entry in
            switch entry {
            case .project(let project): return project == id ? nil : entry
            case .group(var group):
                group.projectIDs.removeAll { $0 == id }
                return .group(group)
            }
        }
    }

    /// Same top-level item: same project id, or same group id (a group's members may differ between copies).
    private static func isSame(_ lhs: SidebarEntry, _ rhs: SidebarEntry) -> Bool {
        switch (lhs, rhs) {
        case (.project(let lhs), .project(let rhs)): lhs == rhs
        case (.group(let lhs), .group(let rhs)): lhs.id == rhs.id
        default: false
        }
    }

    private static func isGroup(_ entry: SidebarEntry, _ id: GroupID) -> Bool {
        if case .group(let group) = entry { group.id == id } else { false }
    }
}
