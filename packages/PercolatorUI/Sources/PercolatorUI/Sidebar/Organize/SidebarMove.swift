import Foundation
import PercolatorClient
import PercolatorProtocol

/// Move Up / Move Down (#509): a row's accessibility actions, the reorder that needs no drag. One step among its
/// siblings, never across containers (a project stays in its group or at the top level: Move to Group changes that; a
/// session stays in its project and under its parent). Under the sort rules of a drag (`SidebarDrop.canDrag`). Pure.
public enum SidebarMove {
    public enum Direction: Sendable { case up, down }

    /// The ops moving `id` one step `direction` among its siblings (`rows` = the shown rows, `layout` = `store.sidebar`);
    /// [] at the end of its run, under a non-manual sort, or for an unknown row.
    public static func ops(moving id: SidebarRowID, _ direction: Direction, rows: [SidebarDrop.Slot], layout: SidebarLayout) -> [SidebarOp] {
        guard SidebarDrop.canDrag(SidebarDragPayload(id: id).kind, in: layout) else { return [] }
        switch id {
        case .project(let project):
            if let group = layout.entries.lazy.compactMap({ entry -> SidebarGroup? in
                if case .group(let group) = entry, group.projectIDs.contains(project) { group } else { nil }
            }).first {
                guard let before = neighbour(of: project, in: group.projectIDs, direction) else { return [] }
                return SidebarReorder.ops(moveProject: project, toGroup: group.id, beforeInGroup: before, in: layout)
            }
            guard let before = topLevelNeighbour(of: .project(project), in: layout, direction) else { return [] }
            return SidebarReorder.ops(moveProject: project, toTopLevelBefore: before, in: layout)
        case .group(let group):
            guard let before = topLevelNeighbour(of: .group(SidebarGroup(id: group, name: "")), in: layout, direction) else { return [] }
            return SidebarReorder.ops(moveGroup: group, before: before, in: layout)
        case .session(let session):
            return sessionOps(session, direction, rows: rows, layout: layout)
        }
    }

    /// The slot a step lands before, among `items`: up = the item above; down = the one after the item below (nil:
    /// the end). Nil (outer) when `id` is already at that end or absent.
    private static func neighbour<T: Equatable>(of id: T, in items: [T], _ direction: Direction) -> T?? {
        guard let index = items.firstIndex(of: id) else { return nil }
        switch direction {
        case .up: return index > 0 ? .some(items[index - 1]) : nil
        case .down:
            guard index + 1 < items.count else { return nil }
            return .some(index + 2 < items.count ? items[index + 2] : nil)
        }
    }

    /// Among the entries of its own space (#1582): the layout lists every space's, and the others aren't shown.
    private static func topLevelNeighbour(of entry: SidebarEntry, in layout: SidebarLayout, _ direction: Direction) -> SidebarEntry?? {
        guard let own = layout.entries.first(where: { key($0) == key(entry) }) else { return nil }
        let entries = layout.entries.filter { layout.space(of: $0) == layout.space(of: own) }
        guard let found = neighbour(of: key(own), in: entries.map(key), direction) else { return nil }
        return .some(found.flatMap { key in entries.first { self.key($0) == key } })
    }

    /// A top-level entry's identity (a group's members may differ between copies).
    private static func key(_ entry: SidebarEntry) -> SidebarRowID {
        switch entry {
        case .project(let project): .project(project)
        case .group(let group): .group(group.id)
        }
    }

    /// A session steps over the shown sibling above or below it (same project, same parent): up = before that sibling;
    /// down = before whatever follows that sibling in the flat order (children keep to their parent whatever their
    /// flat position).
    private static func sessionOps(_ session: SessionID, _ direction: Direction, rows: [SidebarDrop.Slot], layout: SidebarLayout) -> [SidebarOp] {
        guard let source = rows.first(where: { $0.id == .session(session) }), let project = source.project,
              let order = layout.sessionOrder[project] else { return [] }
        let siblings = rows.compactMap { slot -> SessionID? in
            guard case .session(let id) = slot.id, slot.project == project, slot.parent == source.parent else { return nil }
            return id
        }
        guard let index = siblings.firstIndex(of: session) else { return [] }
        switch direction {
        case .up:
            guard index > 0 else { return [] }
            return SidebarReorder.ops(moveSession: session, in: project, before: siblings[index - 1], layout: layout)
        case .down:
            guard index + 1 < siblings.count, let position = order.firstIndex(of: siblings[index + 1]) else { return [] }
            let following = order[(position + 1)...].first { $0 != session }
            return SidebarReorder.ops(moveSession: session, in: project, before: following, layout: layout)
        }
    }
}
