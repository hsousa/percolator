import Foundation

/// How the sidebar orders projects. `alphabetical` is a pure reading order; the stored manual order is kept underneath. Added in 66 (#304).
public enum ProjectSort: String, Codable, Sendable { case manual, alphabetical }

/// How the sidebar orders a project's sessions. `recentActivity` is a pure reading order; the stored manual order is kept underneath. Added in 66 (#304).
public enum SessionSort: String, Codable, Sendable { case manual, recentActivity }

/// Decodes a value or nothing, so one bad element never fails its container.
private struct Lossy<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: any Decoder) throws { value = try? Value(from: decoder) }
}

/// A named, flat group of projects (groups never nest). Added in 66 (#304).
public struct SidebarGroup: Codable, Hashable, Sendable, Identifiable {
    public var id: GroupID
    public var name: String
    public var projectIDs: [ProjectID]
    /// The space it and its members are in (`SidebarLayout.space(of:)` reads it). Added in 231 (#1579).
    public var space: SpaceID?

    public init(id: GroupID, name: String, projectIDs: [ProjectID] = [], space: SpaceID? = nil) {
        self.id = id
        self.name = name
        self.projectIDs = projectIDs
        self.space = space
    }

    private enum CodingKeys: String, CodingKey { case id, name, projectIDs, space }

    /// `id` and `name` are required (else the group fails to decode and `SidebarLayout` drops it); malformed or non-array
    /// `projectIDs` drop only the bad ids.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(GroupID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        let raw = try? container.decodeIfPresent([Lossy<ProjectID>].self, forKey: .projectIDs)
        projectIDs = (raw ?? nil)?.compactMap(\.value) ?? []
        space = (try? container.decodeIfPresent(SpaceID.self, forKey: .space)) ?? nil
    }
}

/// A top-level sidebar item: a project or a group. Wire: `{"kind":"project","id":...}` / `{"kind":"group","group":{...}}`;
/// an unknown kind fails this decode and is dropped by `SidebarLayout`'s lossy `entries` decode. Added in 66 (#304).
public enum SidebarEntry: Codable, Hashable, Sendable {
    case project(ProjectID)
    case group(SidebarGroup)

    private enum CodingKeys: String, CodingKey { case kind, id, group }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        switch kind {
        case "project": self = .project(try container.decode(ProjectID.self, forKey: .id))
        case "group": self = .group(try container.decode(SidebarGroup.self, forKey: .group))
        default:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: container, debugDescription: "Unknown sidebar entry kind: \(kind)")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .project(let id):
            try container.encode("project", forKey: .kind)
            try container.encode(id, forKey: .id)
        case .group(let group):
            try container.encode("group", forKey: .kind)
            try container.encode(group, forKey: .group)
        }
    }
}

/// A top-level entry as `SidebarLayout` sends it: the entry's own keys, plus a loose project's `space` (a group carries its
/// own). An older peer ignores the key.
private struct PlacedEntry: Codable {
    let entry: SidebarEntry
    let space: SpaceID?

    private enum CodingKeys: String, CodingKey { case space }

    init(entry: SidebarEntry, space: SpaceID?) {
        self.entry = entry
        self.space = space
    }

    init(from decoder: any Decoder) throws {
        entry = try SidebarEntry(from: decoder)
        space = (try? decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(SpaceID.self, forKey: .space)) ?? nil
    }

    func encode(to encoder: any Encoder) throws {
        try entry.encode(to: encoder)
        guard let space else { return }
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(space, forKey: .space)
    }
}

/// The host-wide sidebar layout the daemon owns: manual order, custom groups, per-project session order and the two sort modes.
/// `effective(projects:sessions:)` is the one ordering rule, used by the daemon and every client. Added in 66 (#304).
///
/// Wire: `sessionOrder` is a JSON object keyed by the project id string; `entries` decode drops entries that fail (unknown kind);
/// an unknown sort raw value reads as `manual`; every key is optional on decode.
public struct SidebarLayout: Codable, Hashable, Sendable {
    public var entries: [SidebarEntry]
    public var sessionOrder: [ProjectID: [SessionID]]
    public var projectSort: ProjectSort
    public var sessionSort: SessionSort
    /// The host's spaces, in order (#1579, ADR 0060). The daemon always has one; empty = a daemon before 231. Sent only
    /// when there are any. Added in 231.
    public var spaces: [SidebarSpace]
    /// The space of each top-level project; one in a group is in its group's (`SidebarGroup.space`). Read both through
    /// `space(of:)` / `space(containing:)`. Wire: `space` on the project's entry. Added in 231.
    public var projectSpaces: [ProjectID: SpaceID]

    public static let empty = SidebarLayout()

    public init(
        entries: [SidebarEntry] = [], sessionOrder: [ProjectID: [SessionID]] = [:],
        projectSort: ProjectSort = .manual, sessionSort: SessionSort = .manual,
        spaces: [SidebarSpace] = [], projectSpaces: [ProjectID: SpaceID] = [:]
    ) {
        self.entries = entries
        self.sessionOrder = sessionOrder
        self.projectSort = projectSort
        self.sessionSort = sessionSort
        self.spaces = spaces
        self.projectSpaces = projectSpaces
    }

    private enum CodingKeys: String, CodingKey { case entries, sessionOrder, projectSort, sessionSort, spaces }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let placed = (try container.decodeIfPresent([Lossy<PlacedEntry>].self, forKey: .entries) ?? []).compactMap(\.value)
        entries = placed.map(\.entry)
        var projectSpaces: [ProjectID: SpaceID] = [:]
        for item in placed {
            // The first occurrence of a project wins (`effective`), so its space does too.
            if case .project(let id) = item.entry, let space = item.space, projectSpaces[id] == nil { projectSpaces[id] = space }
        }
        self.projectSpaces = projectSpaces
        spaces = ((try? container.decodeIfPresent([Lossy<SidebarSpace>].self, forKey: .spaces)) ?? nil)?.compactMap(\.value) ?? []
        var order: [ProjectID: [SessionID]] = [:]
        let raw = try container.decodeIfPresent([String: Lossy<[Lossy<SessionID>]>].self, forKey: .sessionOrder) ?? [:]
        for (key, ids) in raw {
            guard let project = ProjectID(string: key), let ids = ids.value else { continue }
            order[project] = ids.compactMap(\.value)
        }
        sessionOrder = order
        projectSort = (try? container.decodeIfPresent(ProjectSort.self, forKey: .projectSort)) ?? .manual
        sessionSort = (try? container.decodeIfPresent(SessionSort.self, forKey: .sessionSort)) ?? .manual
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(entries.map { entry in
            if case .project(let id) = entry { PlacedEntry(entry: entry, space: projectSpaces[id]) } else { PlacedEntry(entry: entry, space: nil) }
        }, forKey: .entries)
        if !spaces.isEmpty { try container.encode(spaces, forKey: .spaces) }
        try container.encode(Dictionary(uniqueKeysWithValues: sessionOrder.map { ($0.key.description, $0.value) }), forKey: .sessionOrder)
        try container.encode(projectSort, forKey: .projectSort)
        try container.encode(sessionSort, forKey: .sessionSort)
    }

    /// The layout with unknown/duplicate ids dropped, missing projects and sessions appended and the sort modes applied.
    ///
    /// Alphabetical order uses `localizedStandardCompare`, so it may differ by locale between clients: the daemon-sent
    /// effective layout is authoritative for display. The output MUST NOT be persisted
    /// as the stored layout: under `.alphabetical` / `.recentActivity` it reorders, while the stored manual order is kept
    /// underneath.
    ///
    /// A project's workspace (`Project.workspaceSessionID`) is never in its session order (ADR 0067).
    ///
    /// Order of rules: the first occurrence of a project id wins (across top level and groups; unknown ids dropped), the first
    /// group with an id wins (empty groups stay), projects missing from the layout are appended top-level by `createdAt` (nil
    /// first) then id, every entry names its space (`resolvingSpaces`), then `projectSort == .alphabetical` fills the project
    /// slots (each space's top level; each group's members) with projects sorted by name then id while group entries keep
    /// their position. Each project's session order drops ids of other
    /// projects and duplicates, appends missing sessions by `createdAt` then id, and
    /// `sessionSort == .recentActivity` sorts it by `lastActivityAt` descending then id.
    public func effective(projects: [Project], sessions: [Session]) -> SidebarLayout {
        let byID = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var placed = Set<ProjectID>()
        var groupIDs = Set<GroupID>()
        var result: [SidebarEntry] = []
        for entry in entries {
            switch entry {
            case .project(let id):
                if byID[id] != nil, placed.insert(id).inserted { result.append(entry) }
            case .group(var group):
                guard groupIDs.insert(group.id).inserted else { continue }
                group.projectIDs = group.projectIDs.filter { byID[$0] != nil && placed.insert($0).inserted }
                result.append(.group(group))
            }
        }
        let missing = byID.values.filter { !placed.contains($0.id) }.sorted {
            switch ($0.createdAt, $1.createdAt) {
            case (nil, nil): $0.id.description < $1.id.description
            case (nil, _): true
            case (_, nil): false
            case (let lhs?, let rhs?): lhs == rhs ? $0.id.description < $1.id.description : lhs < rhs
            }
        }
        result += missing.map { .project($0.id) }
        var placedLayout = SidebarLayout(entries: result, spaces: spaces, projectSpaces: projectSpaces).resolvingSpaces()
        if projectSort == .alphabetical { placedLayout.sortAlphabetically(projects: byID) }

        let sessionsByProject = Dictionary(grouping: sessions, by: \.projectID)
        var order: [ProjectID: [SessionID]] = [:]
        for (id, project) in byID {
            order[id] = sessionIDs(of: project, sessions: (sessionsByProject[id] ?? []).filter { $0.id != project.workspaceSessionID })
        }
        return SidebarLayout(
            entries: placedLayout.entries, sessionOrder: order, projectSort: projectSort, sessionSort: sessionSort,
            spaces: placedLayout.spaces, projectSpaces: placedLayout.projectSpaces
        )
    }

    /// Each space's loose projects sort among the slots they hold, so none trades places with one of another space.
    private mutating func sortAlphabetically(projects: [ProjectID: Project]) {
        func sorted(_ ids: [ProjectID]) -> [ProjectID] {
            ids.sorted {
                let lhs = projects[$0]?.name ?? "", rhs = projects[$1]?.name ?? ""
                switch lhs.localizedStandardCompare(rhs) {
                case .orderedAscending: return true
                case .orderedDescending: return false
                case .orderedSame: return $0.description < $1.description
                }
            }
        }
        let loose = entries.compactMap { if case .project(let id) = $0 { id } else { nil } }
        var bySpace = Dictionary(grouping: loose) { projectSpaces[$0] }.mapValues { sorted($0)[...] }
        entries = entries.map { entry in
            switch entry {
            case .project(let id):
                return bySpace[projectSpaces[id]]?.popFirst().map(SidebarEntry.project) ?? entry
            case .group(var group):
                group.projectIDs = sorted(group.projectIDs)
                return .group(group)
            }
        }
    }

    private func sessionIDs(of project: Project, sessions: [Session]) -> [SessionID] {
        let byID = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<SessionID>()
        var ordered = (sessionOrder[project.id] ?? []).filter { byID[$0] != nil && seen.insert($0).inserted }
        let missing = byID.values.filter { !seen.contains($0.id) }.sorted {
            $0.createdAt == $1.createdAt ? $0.id.description < $1.id.description : $0.createdAt < $1.createdAt
        }
        ordered += missing.map(\.id)
        guard sessionSort == .recentActivity else { return ordered }
        return ordered.sorted {
            guard let lhs = byID[$0], let rhs = byID[$1] else { return false }
            return lhs.lastActivityAt == rhs.lastActivityAt ? $0.description < $1.description : lhs.lastActivityAt > rhs.lastActivityAt
        }
    }

    /// Flattened project order of an effective layout: top-level projects and group members in display order.
    public var projectIDs: [ProjectID] {
        entries.flatMap { entry -> [ProjectID] in
            switch entry {
            case .project(let id): [id]
            case .group(let group): group.projectIDs
            }
        }
    }
}

/// One edit of the layout; `sidebar.apply` takes an atomic batch. Added in 66 (#304).
public enum SidebarOp: Codable, Hashable, Sendable {
    /// `group` nil = top level; `index` among that container's items, clamped. At the top level `space` (231) moves it to
    /// that space, `index` then among the space's entries; nil keeps the space it is in (its old group's when it leaves
    /// one). Into a group it takes the group's space, whatever `space` says.
    case moveProject(ProjectID, group: GroupID?, index: Int, space: SpaceID? = nil)
    /// `index` among the top-level entries, clamped; with `space` (231) among that space's, which it moves to.
    case moveGroup(GroupID, index: Int, space: SpaceID? = nil)
    /// Client-generated id; members move from wherever they are. `space` (231) as in `moveGroup`; nil = its first member's,
    /// or the first space without members.
    case createGroup(GroupID, name: String, index: Int, projectIDs: [ProjectID], space: SpaceID? = nil)
    case renameGroup(GroupID, name: String)
    /// Its projects become top-level entries in the group's position.
    case deleteGroup(GroupID)
    case moveSession(ProjectID, SessionID, index: Int)
    case setProjectSort(ProjectSort)
    case setSessionSort(SessionSort)
    /// Client-generated id; `index` among the spaces, clamped. Added in 231 (#1579), as are the three below: only for a
    /// daemon that has spaces (an older one refuses the whole batch).
    case createSpace(SpaceID, name: String, icon: SpaceIcon, color: SpaceColor, index: Int)
    /// Changes what isn't nil.
    case editSpace(SpaceID, name: String? = nil, icon: SpaceIcon? = nil, color: SpaceColor? = nil)
    case moveSpace(SpaceID, index: Int)
    /// Its entries move to the end of `into`, in their order. The last space can't be deleted.
    case deleteSpace(SpaceID, into: SpaceID)
}

/// `sidebar.apply` parameters: an atomic batch (any invalid op rejects the batch).
public struct SidebarApplyParams: Codable, Hashable, Sendable {
    public static let maxOps = 64
    public var ops: [SidebarOp]

    public init(ops: [SidebarOp]) {
        self.ops = ops
    }
}
