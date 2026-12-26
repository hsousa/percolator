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
        case .moveProject(let id, let group, let index, let space):
            guard projects[id] != nil else { throw notFound("project \(id)") }
            if let group { guard groupIndex(group, in: layout) != nil else { throw notFound("group \(group)") } }
            if let space { _ = try spaceIndex(space, in: layout) }
            let current = layout.space(containing: id)
            detach(id, from: &layout)
            if let group, let at = groupIndex(group, in: layout), case .group(var target) = layout.entries[at] {
                target.projectIDs.insert(id, at: clamp(index, target.projectIDs.count))
                layout.entries[at] = .group(target)
            } else {
                layout.projectSpaces[id] = space ?? current
                insert(.project(id), at: index, in: space, of: &layout)
            }
        case .moveGroup(let id, let index, let space):
            guard let at = groupIndex(id, in: layout), case .group(var group) = layout.entries[at] else { throw notFound("group \(id)") }
            if let space {
                _ = try spaceIndex(space, in: layout)
                group.space = space
            }
            layout.entries.remove(at: at)
            insert(.group(group), at: index, in: space, of: &layout)
        case .createGroup(let id, let name, let index, let projectIDs, let space):
            let trimmed = try validName(name, in: layout, excluding: nil)
            guard groupIndex(id, in: layout) == nil else { throw invalid("Group \(id) already exists") }
            var members: [ProjectID] = []
            for project in projectIDs {
                guard projects[project] != nil else { throw notFound("project \(project)") }
                if !members.contains(project) { members.append(project) }
            }
            if let space { _ = try spaceIndex(space, in: layout) }
            let home = space ?? members.first.flatMap { layout.space(containing: $0) } ?? layout.spaces.first?.id
            for project in members { detach(project, from: &layout) }
            insert(.group(SidebarGroup(id: id, name: trimmed, projectIDs: members, space: home)), at: index, in: space, of: &layout)
        case .renameGroup(let id, let name):
            guard let at = groupIndex(id, in: layout), case .group(var group) = layout.entries[at] else { throw notFound("group \(id)") }
            group.name = try validName(name, in: layout, excluding: id)
            layout.entries[at] = .group(group)
        case .deleteGroup(let id):
            guard let at = groupIndex(id, in: layout), case .group(let group) = layout.entries[at] else { throw notFound("group \(id)") }
            let space = layout.space(of: .group(group))
            layout.entries.replaceSubrange(at...at, with: group.projectIDs.map { SidebarEntry.project($0) })
            for project in group.projectIDs { layout.projectSpaces[project] = space }
        case .moveSession(let projectID, let sessionID, let index):
            guard projects[projectID] != nil else { throw notFound("project \(projectID)") }
            guard let session = sessions[sessionID], session.projectID == projectID else {
                throw invalid("Session \(sessionID) is not in project \(projectID)")
            }
            var order = layout.sessionOrder[projectID] ?? []
            order.removeAll { $0 == sessionID }
            order.insert(sessionID, at: clamp(index, order.count))
            layout.sessionOrder[projectID] = order
        case .setProjectSort(let sort):
            layout.projectSort = sort
        case .setSessionSort(let sort):
            layout.sessionSort = sort
        case .createSpace, .editSpace, .moveSpace, .deleteSpace:
            try applySpace(op, to: &layout)
        }
    }

    /// The ops on the spaces themselves (#1579, ADR 0060).
    private static func applySpace(_ op: SidebarOp, to layout: inout SidebarLayout) throws {
        switch op {
        case .createSpace(let id, let name, let icon, let color, let index):
            guard !layout.spaces.contains(where: { $0.id == id }) else { throw invalid("Space \(id) already exists") }
            let space = SidebarSpace(id: id, name: try validSpaceName(name, in: layout, excluding: nil), icon: try validIcon(icon), color: color)
            layout.spaces.insert(space, at: clamp(index, layout.spaces.count))
        case .editSpace(let id, let name, let icon, let color):
            let at = try spaceIndex(id, in: layout)
            if let name { layout.spaces[at].name = try validSpaceName(name, in: layout, excluding: id) }
            if let icon { layout.spaces[at].icon = try validIcon(icon) }
            if let color { layout.spaces[at].color = color }
        case .moveSpace(let id, let index):
            let space = layout.spaces.remove(at: try spaceIndex(id, in: layout))
            layout.spaces.insert(space, at: clamp(index, layout.spaces.count))
        case .deleteSpace(let id, let target):
            let at = try spaceIndex(id, in: layout)
            _ = try spaceIndex(target, in: layout)
            // Also what keeps the last one: there is no other to name.
            guard id != target else { throw invalid("A deleted space's projects need another space to go to") }
            let moved = layout.entries(in: id)
            layout.entries = layout.entries.filter { layout.space(of: $0) != id }
            for entry in moved {
                switch entry {
                case .project(let project):
                    layout.projectSpaces[project] = target
                    layout.entries.append(entry)
                case .group(var group):
                    group.space = target
                    layout.entries.append(.group(group))
                }
            }
            layout.spaces.remove(at: at)
        default:
            break
        }
    }

    /// Inserts a top-level entry: with `space` at `index` among that space's entries, else among all of them; clamped.
    private static func insert(_ entry: SidebarEntry, at index: Int, in space: SpaceID?, of layout: inout SidebarLayout) {
        guard let space else { return layout.entries.insert(entry, at: clamp(index, layout.entries.count)) }
        let slots = layout.entries.indices.filter { layout.space(of: layout.entries[$0]) == space }
        let slot = clamp(index, slots.count)
        layout.entries.insert(entry, at: slot < slots.count ? slots[slot] : slots.last.map { $0 + 1 } ?? layout.entries.count)
    }

    /// Removes a project from the stored layout (top level, groups and `sessionOrder`); used when the project is removed.
    static func pruning(_ project: ProjectID, from layout: SidebarLayout) -> SidebarLayout {
        var layout = layout
        detach(project, from: &layout)
        layout.sessionOrder[project] = nil
        return layout
    }

    private static func detach(_ id: ProjectID, from layout: inout SidebarLayout) {
        layout.projectSpaces[id] = nil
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

    private static func spaceIndex(_ id: SpaceID, in layout: SidebarLayout) throws -> Int {
        guard let index = layout.spaces.firstIndex(where: { $0.id == id }) else { throw notFound("space \(id)") }
        return index
    }

    private static func validSpaceName(_ name: String, in layout: SidebarLayout, excluding: SpaceID?) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw invalid("A space needs a name") }
        if let taken = layout.spaces.first(where: { $0.id != excluding && $0.name.lowercased() == trimmed.lowercased() }) {
            throw invalid("A space named \(taken.name) already exists")
        }
        return trimmed
    }

    private static func validIcon(_ icon: SpaceIcon) throws -> SpaceIcon {
        switch icon {
        case .letter: return icon
        case .symbol(let name):
            guard IconSymbolRule.isValid(name) else {
                throw invalid("An icon symbol is a non-empty SF Symbol name of at most \(IconSymbolRule.maxBytes) bytes")
            }
            return icon
        case .emoji(let emoji):
            guard EmojiRule.isValid(emoji) else { throw invalid("An emoji icon is exactly one emoji") }
            return icon
        case .unknown: throw invalid("This version doesn't know that kind of icon")
        }
    }

    private static func clamp(_ index: Int, _ count: Int) -> Int { min(max(index, 0), count) }
    private static func notFound(_ what: String) -> ProtocolError { ProtocolError(code: .notFound, message: "No such \(what)") }
    private static func invalid(_ message: String) -> ProtocolError { ProtocolError(code: .invalidRequest, message: message) }
}
