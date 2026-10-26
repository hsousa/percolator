import Foundation
import PercolatorProtocol

/// Which tab is selected in each region of a session. Selection is per client (two windows may differ); what tabs are
/// open, and the region sizes, belong to the daemon's `SessionLayout`.
public struct SurfaceSelection: Codable, Equatable, Sendable {
    public var main: Surface?
    public var bottom: Surface?
    public var side: Surface?

    public init(main: Surface? = nil, bottom: Surface? = nil, side: Surface? = nil) {
        self.main = main
        self.bottom = bottom
        self.side = side
    }

    public subscript(region: LayoutRegion) -> Surface? {
        get {
            switch region {
            case .main: main
            case .bottom: bottom
            case .side: side
            }
        }
        set {
            switch region {
            case .main: main = newValue
            case .bottom: bottom = newValue
            case .side: side = newValue
            }
        }
    }

    /// Each region's stored selection if that tab is still open in it, else the region's first tab (nil if empty).
    public func resolved(in layout: SessionLayout) -> SurfaceSelection {
        var result = SurfaceSelection()
        for region in LayoutRegion.allCases {
            let open = layout.surfaces(in: region)
            result[region] = self[region].flatMap { open.contains($0) ? $0 : nil } ?? open.first
        }
        return result
    }
}

/// What one window restores on relaunch: selected host and session, per-session tab selection, composer drafts, sidebar filter and
/// which projects show their archived sessions. Persisted by the app as a string in `@SceneStorage`; reconciled with the daemon's sessions once connected.
public struct ClientSceneState: Codable, Equatable, Sendable {
    /// The host the sidebar shows; nil is This Mac (`.local` is stored as nil, so This Mac has one form). A session's
    /// id is qualified by the daemon's `HostID`, not by this.
    public var selectedHost: HostRef? {
        didSet { if selectedHost == .local { selectedHost = nil } }
    }
    public var selectedSession: SessionID?
    /// Keyed by `SessionID.description` (JSON object keys must be strings).
    public var selections: [String: SurfaceSelection]
    public var sidebarFilter: String
    /// Projects whose archived sessions the sidebar lists.
    public var showArchived: Set<ProjectID>
    /// The focused surface per session, keyed like `selections`.
    public var focus: [String: Surface]
    /// Unsent composer text per agent, keyed by `AgentID.description`. Client state: a draft is not the daemon's.
    public var drafts: [String: String]
    /// The sidebar's collapsed project groups, one `<host>\n<parent folder path>` key per group (the path is the raw
    /// `Project.parentPath`), so a folder shared by two hosts collapses on one only. Use `isCollapsed(group:)`.
    public var collapsedGroups: Set<String>

    public init(
        selectedHost: HostRef? = nil, selectedSession: SessionID? = nil, selections: [String: SurfaceSelection] = [:],
        sidebarFilter: String = "", showArchived: Set<ProjectID> = [],
        focus: [String: Surface] = [:], drafts: [String: String] = [:], collapsedGroups: Set<String> = []
    ) {
        self.selectedHost = selectedHost == .local ? nil : selectedHost
        self.selectedSession = selectedSession
        self.selections = selections
        self.sidebarFilter = sidebarFilter
        self.showArchived = showArchived
        self.focus = focus
        self.drafts = drafts
        self.collapsedGroups = collapsedGroups
    }

    private enum CodingKeys: String, CodingKey { case selectedHost, selectedSession, selections, sidebarFilter, showArchived, focus, drafts, collapsedGroups }

    /// Tolerant: any field may be missing (an older app version wrote the string).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // A host in a form this version can't read (a newer app's) falls back to This Mac instead of losing the rest.
        let host = (try? container.decodeIfPresent(HostRef.self, forKey: .selectedHost)) ?? nil
        selectedHost = host == .local ? nil : host
        selectedSession = try container.decodeIfPresent(SessionID.self, forKey: .selectedSession)
        selections = try container.decodeIfPresent([String: SurfaceSelection].self, forKey: .selections) ?? [:]
        sidebarFilter = try container.decodeIfPresent(String.self, forKey: .sidebarFilter) ?? ""
        showArchived = try container.decodeIfPresent(Set<ProjectID>.self, forKey: .showArchived) ?? []
        focus = try container.decodeIfPresent([String: Surface].self, forKey: .focus) ?? [:]
        drafts = try container.decodeIfPresent([String: String].self, forKey: .drafts) ?? [:]
        collapsedGroups = (try? container.decodeIfPresent(Set<String>.self, forKey: .collapsedGroups)) ?? []
    }

    public func selection(in session: Session) -> SurfaceSelection {
        (selections[session.id.description] ?? SurfaceSelection()).resolved(in: session.effectiveLayout)
    }

    /// Selects `surface` in whichever region the session's layout has it; a surface that isn't open is ignored.
    public mutating func select(_ surface: Surface, in session: Session) {
        guard let region = session.effectiveLayout.region(of: surface) else { return }
        var current = selections[session.id.description] ?? SurfaceSelection()
        current[region] = surface
        selections[session.id.description] = current
    }

    /// The session's focused surface if it is still open in its layout, else nil.
    public func focus(in session: Session) -> Surface? {
        guard let surface = focus[session.id.description], session.effectiveLayout.region(of: surface) != nil else { return nil }
        return surface
    }

    /// Remembers `surface` as the session's focus; a surface that isn't open is ignored.
    public mutating func setFocus(_ surface: Surface, in session: Session) {
        guard session.effectiveLayout.region(of: surface) != nil else { return }
        focus[session.id.description] = surface
    }

    /// Records `surface` as the session's focus without checking the layout: for a tab the daemon is about to add, whose
    /// session snapshot has not arrived yet. `focus(in:)` still validates on read, so a surface that never appears is ignored.
    public mutating func rememberFocus(_ surface: Surface, in session: SessionID) {
        focus[session.description] = surface
    }

    /// Records the selected tab of `region` without checking the layout (see `rememberFocus`); `selection(in:)` resolves it on read.
    public mutating func rememberSelection(_ surface: Surface, in region: LayoutRegion, session: SessionID) {
        var current = selections[session.description] ?? SurfaceSelection()
        current[region] = surface
        selections[session.description] = current
    }

    /// The agent's unsent composer text ("" when there is none).
    public func draft(for agent: AgentID) -> String { drafts[agent.description] ?? "" }

    /// Stores the agent's unsent text; an empty draft is removed rather than kept.
    public mutating func setDraft(_ text: String, for agent: AgentID) {
        if text.isEmpty { drafts[agent.description] = nil } else { drafts[agent.description] = text }
    }

    /// Drops the selected session, the per-session selections and focus, and the drafts of sessions that are gone, or
    /// archived while their project's archive is hidden (`showArchived`).
    public func reconciled(with sessions: [Session]) -> ClientSceneState {
        var result = self
        let kept = sessions.filter { $0.status != .archived || showArchived.contains($0.projectID) }
        let keptIDs = Set(kept.map(\.id))
        if let selected = result.selectedSession, !keptIDs.contains(selected) { result.selectedSession = nil }
        let keptKeys = Set(keptIDs.map(\.description))
        result.selections = result.selections.filter { keptKeys.contains($0.key) }
        result.focus = result.focus.filter { keptKeys.contains($0.key) }
        let keptAgents = Set(kept.flatMap(\.agents).map(\.id.description))
        result.drafts = result.drafts.filter { keptAgents.contains($0.key) }
        return result
    }

    /// Makes the sidebar list `session`: shows its project's archive if it is archived, and clears a filter that neither
    /// its name nor its project's matches (the `SidebarModel` rule).
    public mutating func reveal(_ session: Session, in projects: [Project]) {
        if session.status == .archived { showArchived.insert(session.projectID) }
        let query = sidebarFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        let projectName = projects.first { $0.id == session.projectID }?.name ?? ""
        if !projectName.localizedStandardContains(query) && !session.name.localizedStandardContains(query) { sidebarFilter = "" }
    }

    // MARK: Collapsed project groups

    private func groupKey(_ parentPath: String) -> String { "\((selectedHost ?? .local).rawValue)\n\(parentPath)" }

    /// The shown host's collapsed groups, as raw parent folder paths (what `SidebarModel` takes).
    public var collapsedParentPaths: Set<String> {
        let prefix = "\((selectedHost ?? .local).rawValue)\n"
        return Set(collapsedGroups.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) })
    }

    public func isCollapsed(group parentPath: String) -> Bool { collapsedGroups.contains(groupKey(parentPath)) }

    /// Collapses or expands the shown host's group for `parentPath`.
    public mutating func setGroup(_ parentPath: String, collapsed: Bool) {
        if collapsed { collapsedGroups.insert(groupKey(parentPath)) } else { collapsedGroups.remove(groupKey(parentPath)) }
    }

    /// Expands the group `session`'s project is in, so a session being shown is never hidden inside a collapsed group.
    public mutating func expandGroup(containing session: Session, in projects: [Project]) {
        guard let project = projects.first(where: { $0.id == session.projectID }) else { return }
        setGroup(project.parentPath, collapsed: false)
    }

    /// Resets a selected remote host that is no longer registered to This Mac (nil), clearing the selected session with
    /// it (a session id belongs to its host). This Mac is always valid. Other sessions are left for `reconciled(with:)`.
    public func reconciled(withHosts hosts: Set<HostRef>) -> ClientSceneState {
        var result = self
        if let selected = result.selectedHost, !hosts.contains(selected) {
            result.selectedHost = nil
            result.selectedSession = nil
        }
        // A removed host's groups go with it.
        let known = Set(hosts.map { "\($0.rawValue)\n" } + ["local\n"])
        result.collapsedGroups = result.collapsedGroups.filter { key in known.contains { key.hasPrefix($0) } }
        return result
    }

    /// Switches the sidebar to `ref` (`.local` is stored as nil). The same host is a no-op; another host clears the
    /// selected session, which belonged to the previous one.
    public mutating func selectHost(_ ref: HostRef) {
        let target: HostRef? = ref == .local ? nil : ref
        guard target != selectedHost else { return }
        selectedHost = target
        selectedSession = nil
    }

    public func encoded() -> String {
        let encoder = PercolatorJSON.encoder()
        guard let data = try? encoder.encode(self) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Nil for an empty or unreadable string (nothing to restore).
    public init?(encoded: String) {
        guard !encoded.isEmpty, let state = try? PercolatorJSON.decoder().decode(ClientSceneState.self, from: Data(encoded.utf8)) else { return nil }
        self = state
    }
}
