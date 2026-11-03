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

/// One window's Files tab state for a session (#226): expanded folders and the selected path, workspace-relative.
public struct FilesViewState: Codable, Equatable, Sendable {
    /// Bounds what a window keeps (and writes to its scene storage) per session.
    public static let maxExpanded = 500

    /// Sorted, at most `maxExpanded`.
    public private(set) var expanded: [String]
    public var selected: String?

    public init(expanded: Set<String> = [], selected: String? = nil) {
        self.expanded = Array(expanded.sorted().prefix(Self.maxExpanded))
        self.selected = selected
    }

    public var isEmpty: Bool { expanded.isEmpty && selected == nil }

    private enum CodingKeys: String, CodingKey { case expanded, selected }

    /// Tolerant: a field in a form this version can't read is dropped, not the window's whole state; the bound and the
    /// order hold for whatever was written.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let expanded = (try? container.decodeIfPresent([String].self, forKey: .expanded)) ?? nil
        let selected = (try? container.decodeIfPresent(String.self, forKey: .selected)) ?? nil
        self.init(expanded: Set(expanded ?? []), selected: selected)
    }
}

/// One `files` entry decoded on its own, so an unreadable one drops alone.
private struct TolerantFilesViewState: Decodable {
    let state: FilesViewState?

    init(from decoder: any Decoder) throws { state = try? FilesViewState(from: decoder) }
}

/// One `draftAttachments` entry decoded on its own, so an unreadable one drops alone.
private struct TolerantComposerAttachments: Decodable {
    let value: ComposerAttachments?

    init(from decoder: any Decoder) { value = try? ComposerAttachments(from: decoder) }
}

/// What one window restores on relaunch: selected host and session, per-session tab selection, composer drafts, sidebar filter
/// and collapsed groups. Persisted by the app as a string in `@SceneStorage`; reconciled with the daemon's sessions once connected.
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
    /// The focused surface per session, keyed like `selections`.
    public var focus: [String: Surface]
    /// Unsent composer text per agent, keyed by `AgentID.description`. Client state: a draft is not the daemon's.
    public var drafts: [String: String]
    /// Unsent composer attachments per agent, keyed like `drafts` (#130). Encoded with only ready items (`ComposerAttachments`).
    public var draftAttachments: [String: ComposerAttachments]
    /// The sidebar's collapsed project groups, one `<host>\n<parent folder path>` key per group (the path is the raw
    /// `Project.parentPath`), so a folder shared by two hosts collapses on one only. Use `isCollapsed(group:)`.
    public var collapsedGroups: Set<String>
    /// Each session's Files tab state in this window, keyed like `selections` (#226). Empty states are not stored.
    public var files: [String: FilesViewState]

    public init(
        selectedHost: HostRef? = nil, selectedSession: SessionID? = nil, selections: [String: SurfaceSelection] = [:],
        sidebarFilter: String = "",
        focus: [String: Surface] = [:], drafts: [String: String] = [:],
        draftAttachments: [String: ComposerAttachments] = [:], collapsedGroups: Set<String> = [],
        files: [String: FilesViewState] = [:]
    ) {
        self.selectedHost = selectedHost == .local ? nil : selectedHost
        self.selectedSession = selectedSession
        self.selections = selections
        self.sidebarFilter = sidebarFilter
        self.focus = focus
        self.drafts = drafts
        self.draftAttachments = draftAttachments.filter { !$0.value.isEmpty }
        self.collapsedGroups = collapsedGroups
        self.files = files.filter { !$0.value.isEmpty }
    }

    private enum CodingKeys: String, CodingKey {
        case selectedHost, selectedSession, selections, sidebarFilter, focus, drafts, draftAttachments, collapsedGroups, files
    }

    /// Tolerant: any field may be missing (an older app version wrote the string); unknown keys (an older version's
    /// `showArchived`, `collapsedProjects`) are ignored and not written back.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // A host in a form this version can't read (a newer app's) falls back to This Mac instead of losing the rest.
        let host = (try? container.decodeIfPresent(HostRef.self, forKey: .selectedHost)) ?? nil
        selectedHost = host == .local ? nil : host
        selectedSession = try container.decodeIfPresent(SessionID.self, forKey: .selectedSession)
        selections = try container.decodeIfPresent([String: SurfaceSelection].self, forKey: .selections) ?? [:]
        sidebarFilter = try container.decodeIfPresent(String.self, forKey: .sidebarFilter) ?? ""
        focus = try container.decodeIfPresent([String: Surface].self, forKey: .focus) ?? [:]
        drafts = try container.decodeIfPresent([String: String].self, forKey: .drafts) ?? [:]
        let attachments = (try? container.decodeIfPresent([String: TolerantComposerAttachments].self, forKey: .draftAttachments)) ?? nil
        draftAttachments = (attachments ?? [:]).compactMapValues { $0.value.flatMap { $0.isEmpty ? nil : $0 } }
        collapsedGroups = (try? container.decodeIfPresent(Set<String>.self, forKey: .collapsedGroups)) ?? []
        let files = (try? container.decodeIfPresent([String: TolerantFilesViewState].self, forKey: .files)) ?? nil
        self.files = (files ?? [:]).compactMapValues { entry in entry.state.flatMap { $0.isEmpty ? nil : $0 } }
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

    /// The agent's unsent attachments (empty when there are none).
    public func draftAttachments(for agent: AgentID) -> ComposerAttachments { draftAttachments[agent.description] ?? ComposerAttachments() }

    /// An empty draft is removed rather than kept.
    public mutating func setDraftAttachments(_ value: ComposerAttachments, for agent: AgentID) {
        draftAttachments[agent.description] = value.isEmpty ? nil : value
    }

    // MARK: Files (#226)

    public func filesState(for session: SessionID) -> FilesViewState { files[session.description] ?? FilesViewState() }

    /// An empty state is removed rather than kept.
    public mutating func setFilesState(_ state: FilesViewState, for session: SessionID) {
        files[session.description] = state.isEmpty ? nil : state
    }

    /// Drops the selected session, the per-session selections, focus and Files state, and the drafts of sessions that
    /// are gone. An archived session is kept: the Home tab's history opens one though no sidebar lists it.
    public func reconciled(with sessions: [Session]) -> ClientSceneState {
        var result = self
        let keptIDs = Set(sessions.map(\.id))
        if let selected = result.selectedSession, !keptIDs.contains(selected) { result.selectedSession = nil }
        let keptKeys = Set(keptIDs.map(\.description))
        result.selections = result.selections.filter { keptKeys.contains($0.key) }
        result.focus = result.focus.filter { keptKeys.contains($0.key) }
        let keptAgents = Set(sessions.flatMap(\.agents).map(\.id.description))
        result.drafts = result.drafts.filter { keptAgents.contains($0.key) }
        result.draftAttachments = result.draftAttachments.filter { keptAgents.contains($0.key) }
        result.files = result.files.filter { keptKeys.contains($0.key) }
        return result
    }

    /// Makes the sidebar list `session`: clears a filter that neither its name nor its project's matches (the
    /// `SidebarModel` rule). An archived session is listed by no sidebar, so revealing one changes nothing.
    public mutating func reveal(_ session: Session, in projects: [Project]) {
        guard session.status != .archived else { return }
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
