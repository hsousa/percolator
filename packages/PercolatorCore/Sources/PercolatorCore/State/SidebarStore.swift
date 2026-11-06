import Foundation
import PercolatorProtocol

/// Pure rules for the daemon-owned sidebar layout (#304): normalising the stored layout and applying `SidebarOp`s to it.
/// `StateStore` owns the stored value and its persistence. Ops index the manual order, so the stored layout is normalised
/// with both sort modes forced to manual (the sort modes are restored afterwards and never baked into the order).
enum SidebarStore {
    /// `stored` with unknown/duplicate ids dropped and missing projects/sessions appended, sort modes untouched and unapplied.
    static func normalized(_ stored: SidebarLayout, projects: [Project], sessions: [Session]) -> SidebarLayout {
        var manual = stored
        manual.projectSort = .manual
        manual.sessionSort = .manual
        var result = manual.effective(projects: projects, sessions: sessions)
        result.projectSort = stored.projectSort
        result.sessionSort = stored.sessionSort
        return result
    }

    /// Applies one op to a normalised layout. Throws `notFound` / `invalidRequest`; the caller works on a copy.
    static func apply(_ op: SidebarOp, to layout: inout SidebarLayout, projects: [ProjectID: Project], sessions: [SessionID: Session]) throws {
        switch op {
        case .moveProject(let id, let group, let index):
            guard projects[id] != nil else { throw notFound("project \(id)") }
            if let group { guard groupIndex(group, in: layout) != nil else { throw notFound("group \(group)") } }
            detach(id, from: &layout)
            if let group, let at = groupIndex(group, in: layout), case .group(var target) = layout.entries[at] {
                target.projectIDs.insert(id, at: clamp(index, target.projectIDs.count))
                layout.entries[at] = .group(target)
            } else {
                layout.entries.insert(.project(id), at: clamp(index, layout.entries.count))
            }
        case .moveGroup(let id, let index):
            guard let at = groupIndex(id, in: layout) else { throw notFound("group \(id)") }
            let entry = layout.entries.remove(at: at)
            layout.entries.insert(entry, at: clamp(index, layout.entries.count))
        case .createGroup(let id, let name, let index, let projectIDs):
            let trimmed = try validName(name, in: layout, excluding: nil)
            guard groupIndex(id, in: layout) == nil else { throw invalid("Group \(id) already exists") }
            var members: [ProjectID] = []
            for project in projectIDs {
                guard projects[project] != nil else { throw notFound("project \(project)") }
                if !members.contains(project) { members.append(project) }
            }
            for project in members { detach(project, from: &layout) }
            layout.entries.insert(.group(SidebarGroup(id: id, name: trimmed, projectIDs: members)), at: clamp(index, layout.entries.count))
        case .renameGroup(let id, let name):
            guard let at = groupIndex(id, in: layout), case .group(var group) = layout.entries[at] else { throw notFound("group \(id)") }
            group.name = try validName(name, in: layout, excluding: id)
            layout.entries[at] = .group(group)
        case .deleteGroup(let id):
            guard let at = groupIndex(id, in: layout), case .group(let group) = layout.entries[at] else { throw notFound("group \(id)") }
            layout.entries.replaceSubrange(at...at, with: group.projectIDs.map { SidebarEntry.project($0) })
        case .moveSession(let projectID, let sessionID, let index):
            guard let project = projects[projectID] else { throw notFound("project \(projectID)") }
            guard let session = sessions[sessionID], session.projectID == projectID else {
                throw invalid("Session \(sessionID) is not in project \(projectID)")
            }
            guard sessionID != project.homeSessionID else { throw invalid("The home session has no place in the order") }
            var order = layout.sessionOrder[projectID] ?? []
            order.removeAll { $0 == sessionID }
            order.insert(sessionID, at: clamp(index, order.count))
            layout.sessionOrder[projectID] = order
        case .setProjectSort(let sort):
            layout.projectSort = sort
        case .setSessionSort(let sort):
            layout.sessionSort = sort
        }
    }

    /// Removes a project from the stored layout (top level, groups and `sessionOrder`); used when the project is removed.
    static func pruning(_ project: ProjectID, from layout: SidebarLayout) -> SidebarLayout {
        var layout = layout
        detach(project, from: &layout)
        layout.sessionOrder[project] = nil
        return layout
    }

    private static func detach(_ id: ProjectID, from layout: inout SidebarLayout) {
        layout.entries = layout.entries.compactMap { entry in
            switch entry {
            case .project(let project): return project == id ? nil : entry
            case .group(var group):
                group.projectIDs.removeAll { $0 == id }
                return .group(group)
            }
        }
    }

    private static func groupIndex(_ id: GroupID, in layout: SidebarLayout) -> Int? {
        layout.entries.firstIndex {
            if case .group(let group) = $0 { return group.id == id }
            return false
        }
    }

    private static func validName(_ name: String, in layout: SidebarLayout, excluding: GroupID?) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw invalid("A group needs a name") }
        let key = trimmed.lowercased()
        for case .group(let group) in layout.entries where group.id != excluding {
            if group.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == key {
                throw invalid("A group named \(group.name) already exists")
            }
        }
        return trimmed
    }

    private static func clamp(_ index: Int, _ count: Int) -> Int { min(max(index, 0), count) }
    private static func notFound(_ what: String) -> ProtocolError { ProtocolError(code: .notFound, message: "No such \(what)") }
    private static func invalid(_ message: String) -> ProtocolError { ProtocolError(code: .invalidRequest, message: message) }
}
