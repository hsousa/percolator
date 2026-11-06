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

    public init(id: GroupID, name: String, projectIDs: [ProjectID] = []) {
        self.id = id
        self.name = name
        self.projectIDs = projectIDs
    }

    private enum CodingKeys: String, CodingKey { case id, name, projectIDs }

    /// `id` and `name` are required (else the group fails to decode and `SidebarLayout` drops it); malformed or non-array
    /// `projectIDs` drop only the bad ids.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(GroupID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        let raw = try? container.decodeIfPresent([Lossy<ProjectID>].self, forKey: .projectIDs)
        projectIDs = (raw ?? nil)?.compactMap(\.value) ?? []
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

    public static let empty = SidebarLayout()

    public init(
        entries: [SidebarEntry] = [], sessionOrder: [ProjectID: [SessionID]] = [:],
        projectSort: ProjectSort = .manual, sessionSort: SessionSort = .manual
    ) {
        self.entries = entries
        self.sessionOrder = sessionOrder
        self.projectSort = projectSort
        self.sessionSort = sessionSort
    }

    private enum CodingKeys: String, CodingKey { case entries, sessionOrder, projectSort, sessionSort }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        entries = (try container.decodeIfPresent([Lossy<SidebarEntry>].self, forKey: .entries) ?? []).compactMap(\.value)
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
        try container.encode(entries, forKey: .entries)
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
    /// Order of rules: the first occurrence of a project id wins (across top level and groups; unknown ids dropped), the first
    /// group with an id wins (empty groups stay), projects missing from the layout are appended top-level by `createdAt` (nil
    /// first) then id, then `projectSort == .alphabetical` fills the project slots (top level; each group's members) with
    /// projects sorted by name then id while group entries keep their position. Each project's session order drops the home
    /// session, ids of other projects and duplicates, appends missing sessions by `createdAt` then id, and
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
        if projectSort == .alphabetical { result = Self.alphabetical(result, projects: byID) }

        let sessionsByProject = Dictionary(grouping: sessions, by: \.projectID)
        var order: [ProjectID: [SessionID]] = [:]
        for (id, project) in byID {
            order[id] = sessionIDs(of: project, sessions: sessionsByProject[id] ?? [])
        }
        return SidebarLayout(entries: result, sessionOrder: order, projectSort: projectSort, sessionSort: sessionSort)
    }

    private static func alphabetical(_ entries: [SidebarEntry], projects: [ProjectID: Project]) -> [SidebarEntry] {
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
        var topLevel = sorted(entries.compactMap { if case .project(let id) = $0 { id } else { nil } })[...]
        return entries.map { entry in
            switch entry {
            case .project:
                return .project(topLevel.removeFirst())
            case .group(var group):
                group.projectIDs = sorted(group.projectIDs)
                return .group(group)
            }
        }
    }

    private func sessionIDs(of project: Project, sessions: [Session]) -> [SessionID] {
        let own = sessions.filter { $0.id != project.homeSessionID }
        let byID = Dictionary(own.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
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
    /// `group` nil = top level; `index` among that container's items, clamped.
    case moveProject(ProjectID, group: GroupID?, index: Int)
    /// `index` among the top-level entries, clamped.
    case moveGroup(GroupID, index: Int)
    /// Client-generated id; members move from wherever they are.
    case createGroup(GroupID, name: String, index: Int, projectIDs: [ProjectID])
    case renameGroup(GroupID, name: String)
    /// Its projects become top-level entries in the group's position.
    case deleteGroup(GroupID)
    case moveSession(ProjectID, SessionID, index: Int)
    case setProjectSort(ProjectSort)
    case setSessionSort(SessionSort)
}

/// `sidebar.apply` parameters: an atomic batch (any invalid op rejects the batch).
public struct SidebarApplyParams: Codable, Hashable, Sendable {
    public static let maxOps = 64
    public var ops: [SidebarOp]

    public init(ops: [SidebarOp]) {
        self.ops = ops
    }
}
