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

    /// `path` (workspace-relative) selected with every folder above it expanded (#476, a preview's Reveal in Files Tab).
    public func revealing(_ path: String) -> FilesViewState {
        var folders = Set(expanded)
        var parent = path.split(separator: "/").dropLast()
        while !parent.isEmpty {
            folders.insert(parent.joined(separator: "/"))
            parent = parent.dropLast()
        }
        return FilesViewState(expanded: folders, selected: path)
    }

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

/// One map entry decoded on its own, so an unreadable one drops alone.
private struct Tolerant<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: any Decoder) { value = try? Value(from: decoder) }
}

/// What a window selects (#892, ADR 0020): a session, or a project (its page). Client-only.
public enum SceneSelection: Hashable, Codable, Sendable {
    case session(SessionID)
    case project(ProjectID)
}

/// What one window restores on relaunch: selected host and session or project (#892), per-session tab selection, composer drafts and
/// collapsed sidebar groups. Persisted by the app as a string in `@SceneStorage`; reconciled with the daemon's sessions once connected.
public struct ClientSceneState: Codable, Equatable, Sendable {
    /// The host the sidebar shows; nil is This Mac (`.local` is stored as nil, so This Mac has one form). A session's
    /// id is qualified by the daemon's `HostID`, not by this.
    public var selectedHost: HostRef? {
        didSet { if selectedHost == .local { selectedHost = nil } }
    }
    /// The selected session; setting one clears `selectedProject` (a window selects one or the other, #892).
    public var selectedSession: SessionID? {
        didSet {
            guard let selectedSession else { return }
            selectedProject = nil
            history.visit(.session(selectedSession))
        }
    }
    /// The project whose page the window shows (#892, ADR 0020); setting one clears `selectedSession`. Client-only.
    public var selectedProject: ProjectID? {
        didSet {
            guard let selectedProject else { return }
            selectedSession = nil
            history.visit(.project(selectedProject))
        }
    }

    /// The sessions and project pages this window visited, for Back/Forward (#367). Client-only.
    public private(set) var history: SelectionHistory

    /// `selectedSession` or `selectedProject`, whichever is set (never both).
    public var selection: SceneSelection? {
        get {
            if let selectedSession { return .session(selectedSession) }
            return selectedProject.map(SceneSelection.project)
        }
        set {
            switch newValue {
            case .session(let id)?: selectedSession = id
            case .project(let id)?: selectedProject = id
            case nil:
                selectedSession = nil
                selectedProject = nil
            }
        }
    }

    /// Keyed by `SessionID.description` (JSON object keys must be strings).
    public var selections: [String: SurfaceSelection]
    /// The focused surface per session, keyed like `selections`.
    public var focus: [String: Surface]
    /// Unsent composer text per agent, keyed by `AgentID.description`. Client state: a draft is not the daemon's.
    public var drafts: [String: String]
    /// Unsent composer attachments per agent, keyed like `drafts` (#130). Encoded with only ready items (`ComposerAttachments`).
    public var draftAttachments: [String: ComposerAttachments]
    /// The sidebar's collapsed groups, one `<host>\n<GroupID.description>` key per group (`<host>` = the shown host's
    /// `HostRef.rawValue`), so collapse state is per client and per host. Use `isCollapsed(group:)`/`collapsedGroupIDs`.
    /// Keys of an older form (`<host>\n<parent folder path>`) are ignored and dropped by `reconciled(withGroups:)`.
    public var collapsedGroups: Set<String>
    /// The sidebar's collapsed projects (#894), keyed like `collapsedGroups` (`<host>\n<ProjectID.description>`): per
    /// client and host. Use `isCollapsed(project:)`/`collapsedProjectIDs`; `reconciled(withProjects:)` drops gone ones.
    public var collapsedProjectKeys: Set<String>
    /// The sidebar's parent sessions whose children are collapsed (#704), keyed like `collapsedGroups`
    /// (`<host>\n<SessionID.description>`). Use `isCollapsed(parent:)`/`collapsedParentIDs`; `reconciled(withParents:)` drops gone ones.
    public var collapsedParentKeys: Set<String>
    /// Each session's Files tab state in this window, keyed like `selections` (#226). Empty states are not stored.
    public var files: [String: FilesViewState]
    /// Whether simulator tabs draw the device's 2D frame (#351); one switch per window, default on.
    public var simulatorShowsFrame: Bool
    /// The Mac window's sidebar (#1560): hidden, and its width as dragged (nil: the standard one; PercolatorUI `SidebarWidth`
    /// bounds what is shown).
    public var sidebarCollapsed: Bool
    public var sidebarWidth: Double?
    /// iOS's local split per session (#1263), keyed like `selections`; the Mac ignores it. Empty splits are not stored.
    public var splits: [String: SessionSplit]
    /// The space each host's sidebar shows (#1579), keyed by `HostRef.rawValue`. Read it through `shownSpace(in:)`.
    public internal(set) var shownSpaces: [String: SpaceID]
    /// What was last selected in each space, keyed like `collapsedGroups` (`<host>\n<SpaceID.description>`).
    public internal(set) var spaceSelections: [String: SceneSelection]

    public init(
        selectedHost: HostRef? = nil, selectedSession: SessionID? = nil, selectedProject: ProjectID? = nil, selections: [String: SurfaceSelection] = [:],
        focus: [String: Surface] = [:], drafts: [String: String] = [:],
        draftAttachments: [String: ComposerAttachments] = [:], collapsedGroups: Set<String> = [],
        collapsedProjectKeys: Set<String> = [], collapsedParentKeys: Set<String> = [], files: [String: FilesViewState] = [:], simulatorShowsFrame: Bool = true,
        sidebarCollapsed: Bool = false, sidebarWidth: Double? = nil, splits: [String: SessionSplit] = [:],
        shownSpaces: [String: SpaceID] = [:], spaceSelections: [String: SceneSelection] = [:]
    ) {
        self.selectedHost = selectedHost == .local ? nil : selectedHost
        self.selectedSession = selectedSession
        self.selectedProject = selectedSession == nil ? selectedProject : nil
        history = SelectionHistory(entries: Self.seed(session: self.selectedSession, project: self.selectedProject))
        self.selections = selections
        self.focus = focus
        self.drafts = drafts
        self.draftAttachments = draftAttachments.filter { !$0.value.isEmpty }
        self.collapsedGroups = collapsedGroups
        self.collapsedProjectKeys = collapsedProjectKeys
        self.collapsedParentKeys = collapsedParentKeys
        self.files = files.filter { !$0.value.isEmpty }
        self.simulatorShowsFrame = simulatorShowsFrame
        self.sidebarCollapsed = sidebarCollapsed
        self.sidebarWidth = sidebarWidth
        self.splits = splits.filter { !$0.value.isEmpty }
        self.shownSpaces = shownSpaces
        self.spaceSelections = spaceSelections
    }

    private enum CodingKeys: String, CodingKey {
        case selectedHost, selectedSession, selectedProject, selections, focus, drafts, draftAttachments, collapsedGroups, collapsedProjectKeys, collapsedParentKeys, files,
             simulatorShowsFrame, sidebarCollapsed, sidebarWidth, history, splits, shownSpaces, spaceSelections
    }

    /// Tolerant: any field may be missing (an older app version wrote the string); unknown keys (an older version's
    /// `showArchived`, `collapsedProjects`, `sidebarFilter`) are ignored and not written back.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // A host in a form this version can't read (a newer app's) falls back to This Mac instead of losing the rest.
        let host = (try? container.decodeIfPresent(HostRef.self, forKey: .selectedHost)) ?? nil
        selectedHost = host == .local ? nil : host
        selectedSession = try container.decodeIfPresent(SessionID.self, forKey: .selectedSession)
        // Never both: a session stored with a project (hand-edited, a newer app's) keeps the session.
        let project = (try? container.decodeIfPresent(ProjectID.self, forKey: .selectedProject)) ?? nil
        selectedProject = selectedSession == nil ? project : nil
        // A state without a history (an older app's) starts it at the restored selection.
        let stored = (try? container.decodeIfPresent(SelectionHistory.self, forKey: .history)) ?? nil
        history = stored ?? SelectionHistory(entries: Self.seed(session: selectedSession, project: selectedProject))
        selections = try container.decodeIfPresent([String: SurfaceSelection].self, forKey: .selections) ?? [:]
        focus = try container.decodeIfPresent([String: Surface].self, forKey: .focus) ?? [:]
        drafts = try container.decodeIfPresent([String: String].self, forKey: .drafts) ?? [:]
        let attachments = (try? container.decodeIfPresent([String: TolerantComposerAttachments].self, forKey: .draftAttachments)) ?? nil
        draftAttachments = (attachments ?? [:]).compactMapValues { $0.value.flatMap { $0.isEmpty ? nil : $0 } }
        collapsedGroups = (try? container.decodeIfPresent(Set<String>.self, forKey: .collapsedGroups)) ?? []
        collapsedProjectKeys = (try? container.decodeIfPresent(Set<String>.self, forKey: .collapsedProjectKeys)) ?? []
        collapsedParentKeys = (try? container.decodeIfPresent(Set<String>.self, forKey: .collapsedParentKeys)) ?? []
        let files = (try? container.decodeIfPresent([String: TolerantFilesViewState].self, forKey: .files)) ?? nil
        self.files = (files ?? [:]).compactMapValues { entry in entry.state.flatMap { $0.isEmpty ? nil : $0 } }
        simulatorShowsFrame = (try? container.decodeIfPresent(Bool.self, forKey: .simulatorShowsFrame)) ?? true
        sidebarCollapsed = (try? container.decodeIfPresent(Bool.self, forKey: .sidebarCollapsed)) ?? false
        sidebarWidth = (try? container.decodeIfPresent(Double.self, forKey: .sidebarWidth)) ?? nil
        let splits = (try? container.decodeIfPresent([String: TolerantSessionSplit].self, forKey: .splits)) ?? nil
        self.splits = (splits ?? [:]).compactMapValues { entry in entry.split.flatMap { $0.isEmpty ? nil : $0 } }
        let shown = (try? container.decodeIfPresent([String: Tolerant<SpaceID>].self, forKey: .shownSpaces)) ?? nil
        shownSpaces = (shown ?? [:]).compactMapValues(\.value)
        let last = (try? container.decodeIfPresent([String: Tolerant<SceneSelection>].self, forKey: .spaceSelections)) ?? nil
        spaceSelections = (last ?? [:]).compactMapValues(\.value)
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

    /// Whether the window shows `session`'s tabs: it is selected, or is the workspace of the selected project.
    public func shows(_ session: Session) -> Bool {
        selectedSession == session.id || (selectedProject == session.projectID && session.isProjectWorkspace)
    }

    /// Applies a `layout.revealed` (#67) from `host`'s store, `session` being that store's mirror of `reveal.sessionID`:
    /// only a window showing that host and session selects the tab, in the region its layout has it. Never touches focus,
    /// the shown host or session; a tab not in the layout (a race, an unknown kind) is ignored. True when it applied.
    @discardableResult
    public mutating func reveal(_ reveal: LayoutRevealParams, on host: HostRef, session: Session?) -> Bool {
        guard (selectedHost ?? .local) == host, let session, session.id == reveal.sessionID, shows(session),
              session.effectiveLayout.region(of: reveal.surface) != nil else { return false }
        select(reveal.surface, in: session)
        return true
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

    // MARK: Split (#1263)

    public func split(for session: SessionID) -> SessionSplit? { splits[session.description] }

    /// An empty split is removed rather than kept.
    public mutating func setSplit(_ split: SessionSplit, for session: SessionID) {
        splits[session.description] = split.isEmpty ? nil : split
    }

    // MARK: Files (#226)

    public func filesState(for session: SessionID) -> FilesViewState { files[session.description] ?? FilesViewState() }

    /// An empty state is removed rather than kept.
    public mutating func setFilesState(_ state: FilesViewState, for session: SessionID) {
        files[session.description] = state.isEmpty ? nil : state
    }

    /// Drops the selected session, the per-session selections, focus and Files state, and the drafts of sessions that
    /// are gone. An archived session is kept: the project page's history opens one though no sidebar lists it.
    public func reconciled(with sessions: [Session]) -> ClientSceneState {
        var result = self
        let keptIDs = Set(sessions.map(\.id))
        if let selected = result.selectedSession, !keptIDs.contains(selected) { result.selectedSession = nil }
        result.history.retain { if case .session(let id) = $0 { keptIDs.contains(id) } else { true } }
        let keptKeys = Set(keptIDs.map(\.description))
        result.selections = result.selections.filter { keptKeys.contains($0.key) }
        result.focus = result.focus.filter { keptKeys.contains($0.key) }
        // A closed agent keeps what was being typed to it, for a reopen.
        let keptAgents = Set(sessions.flatMap(\.ownedAgents).map(\.id.description))
        result.drafts = result.drafts.filter { keptAgents.contains($0.key) }
        result.draftAttachments = result.draftAttachments.filter { keptAgents.contains($0.key) }
        result.files = result.files.filter { keptKeys.contains($0.key) }
        result.splits = result.splits.filter { keptKeys.contains($0.key) }
        result.dropSpaceSelections { if case .session(let id) = $0 { !keptIDs.contains(id) } else { false } }
        return result
    }

    /// Drops a selected project that is no longer in `projects` (removed): nothing is selected, as for a gone session.
    /// A project's workspace (ADR 0067), selected or visited, becomes its project.
    public func reconciled(withProjects projects: [Project]) -> ClientSceneState {
        var result = showingWorkspaces(of: projects)
        if let selected = result.selectedProject, !projects.contains(where: { $0.id == selected }) { result.selectedProject = nil }
        let keptProjects = Set(projects.map(\.id))
        result.history.retain { if case .project(let id) = $0 { keptProjects.contains(id) } else { true } }
        // The shown host's collapse keys of projects that are gone; other hosts' wait for when they are shown.
        let prefix = groupKeyPrefix
        let kept = Set(projects.map { projectKey($0.id) })
        result.collapsedProjectKeys = collapsedProjectKeys.filter { !$0.hasPrefix(prefix) || kept.contains($0) }
        result.dropSpaceSelections { if case .project(let id) = $0 { !keptProjects.contains(id) } else { false } }
        return result
    }

    /// Every way to a session (a link, a notification, the palette, Back) may name a workspace: the window shows its project.
    private func showingWorkspaces(of projects: [Project]) -> ClientSceneState {
        let owners = Dictionary(projects.compactMap { project in project.workspaceSessionID.map { ($0, project.id) } }) { first, _ in first }
        guard !owners.isEmpty else { return self }
        func shown(_ selection: SceneSelection) -> SceneSelection {
            if case .session(let id) = selection, let project = owners[id] { .project(project) } else { selection }
        }
        var result = self
        // The history first: selecting the project then finds it as the shown entry, and records no visit.
        result.history.map(shown)
        if let selection, shown(selection) != selection { result.selection = shown(selection) }
        let prefix = groupKeyPrefix
        for (key, selection) in spaceSelections where key.hasPrefix(prefix) { result.spaceSelections[key] = shown(selection) }
        return result
    }

    /// Forgets the shown host's last selections (#1579) that are gone; other hosts' wait for when they are shown.
    private mutating func dropSpaceSelections(where isGone: (SceneSelection) -> Bool) {
        let prefix = groupKeyPrefix
        spaceSelections = spaceSelections.filter { !$0.key.hasPrefix(prefix) || !isGone($0.value) }
    }

    // MARK: Collapsed projects (#894)

    private func projectKey(_ id: ProjectID) -> String { groupKeyPrefix + id.description }

    /// The shown host's collapsed projects (what `SidebarModel` takes).
    public var collapsedProjectIDs: Set<ProjectID> {
        let prefix = groupKeyPrefix
        return Set(collapsedProjectKeys.compactMap { key in
            key.hasPrefix(prefix) ? ProjectID(string: String(key.dropFirst(prefix.count))) : nil
        })
    }

    public func isCollapsed(project id: ProjectID) -> Bool { collapsedProjectKeys.contains(projectKey(id)) }

    /// Collapses or expands the shown host's project `id`.
    public mutating func setProject(_ id: ProjectID, collapsed: Bool) {
        if collapsed { collapsedProjectKeys.insert(projectKey(id)) } else { collapsedProjectKeys.remove(projectKey(id)) }
    }

    // MARK: Collapsed parents (#704)

    private func parentKey(_ id: SessionID) -> String { groupKeyPrefix + id.description }

    /// The shown host's collapsed parent sessions (what `SidebarModel` takes).
    public var collapsedParentIDs: Set<SessionID> {
        let prefix = groupKeyPrefix
        return Set(collapsedParentKeys.compactMap { key in
            key.hasPrefix(prefix) ? SessionID(string: String(key.dropFirst(prefix.count))) : nil
        })
    }

    public func isCollapsed(parent id: SessionID) -> Bool { collapsedParentKeys.contains(parentKey(id)) }

    /// Collapses or expands the children of the shown host's session `id`.
    public mutating func setParent(_ id: SessionID, collapsed: Bool) {
        if collapsed { collapsedParentKeys.insert(parentKey(id)) } else { collapsedParentKeys.remove(parentKey(id)) }
    }

    /// Drops the shown host's collapse keys of sessions not in `parents` (gone ones); other hosts' wait for when shown.
    public func reconciled(withParents parents: [SessionID]) -> ClientSceneState {
        var result = self
        let prefix = groupKeyPrefix
        let kept = Set(parents.map(parentKey))
        result.collapsedParentKeys = collapsedParentKeys.filter { !$0.hasPrefix(prefix) || kept.contains($0) }
        return result
    }

    // MARK: Collapsed groups (#304)

    var groupKeyPrefix: String { "\((selectedHost ?? .local).rawValue)\n" }

    private func groupKey(_ id: GroupID) -> String { groupKeyPrefix + id.description }

    /// The shown host's collapsed groups (what `SidebarModel` takes). Keys that don't read as a group id (an older
    /// parent-path key) are ignored.
    public var collapsedGroupIDs: Set<GroupID> {
        let prefix = groupKeyPrefix
        return Set(collapsedGroups.compactMap { key in
            guard key.hasPrefix(prefix) else { return nil }
            return Self.groupID(String(key.dropFirst(prefix.count)))
        })
    }

    /// A group id from a key's suffix; nil for an older parent-path key (`/a:b` would otherwise read as host `/a`).
    private static func groupID(_ text: String) -> GroupID? {
        guard let id = GroupID(string: text), !id.host.rawValue.contains("/"), !id.host.rawValue.hasPrefix("~") else { return nil }
        return id
    }

    public func isCollapsed(group id: GroupID) -> Bool { collapsedGroups.contains(groupKey(id)) }

    /// Collapses or expands the shown host's group `id`.
    public mutating func setGroup(_ id: GroupID, collapsed: Bool) {
        if collapsed { collapsedGroups.insert(groupKey(id)) } else { collapsedGroups.remove(groupKey(id)) }
    }

    /// Expands the group `session`'s project is in (per `layout`) and the project itself, so a session being shown is
    /// never hidden inside a collapsed group or project. A project that is top-level or unknown changes nothing.
    public mutating func expandGroup(containing session: Session, in layout: SidebarLayout, projects: [Project]) {
        // The project too (#894): a shown session's row is never hidden inside a collapsed project.
        setProject(session.projectID, collapsed: false)
        expandGroup(containing: session.projectID, in: layout, projects: projects)
    }

    /// Expands the group `project` is in (a project page being shown, #892); top-level or unknown changes nothing.
    public mutating func expandGroup(containing project: ProjectID, in layout: SidebarLayout, projects: [Project]) {
        let effective = layout.effective(projects: projects, sessions: [])
        for entry in effective.entries {
            if case .group(let group) = entry, group.projectIDs.contains(project) {
                setGroup(group.id, collapsed: false)
                return
            }
        }
    }

    /// Drops the shown host's collapse keys for groups not in `groups` (deleted ones) and its keys of an older form.
    /// Other hosts' keys are left for when they are shown (`reconciled(withHosts:)` drops removed hosts').
    public func reconciled(withGroups groups: [GroupID]) -> ClientSceneState {
        var result = self
        let prefix = groupKeyPrefix
        let kept = Set(groups.map(groupKey))
        result.collapsedGroups = collapsedGroups.filter { !$0.hasPrefix(prefix) || kept.contains($0) }
        return result
    }

    /// Resets a selected remote host that is no longer registered to This Mac (nil), clearing the selected session with
    /// it (a session id belongs to its host). This Mac is always valid. Other sessions are left for `reconciled(with:)`.
    public func reconciled(withHosts hosts: Set<HostRef>) -> ClientSceneState {
        var result = self
        if let selected = result.selectedHost, !hosts.contains(selected) {
            result.selectedHost = nil
            result.selection = nil
            result.history = SelectionHistory()
        }
        // A removed host's groups go with it.
        let known = Set(hosts.map { "\($0.rawValue)\n" } + ["local\n"])
        result.collapsedGroups = result.collapsedGroups.filter { key in known.contains { key.hasPrefix($0) } }
        result.collapsedProjectKeys = result.collapsedProjectKeys.filter { key in known.contains { key.hasPrefix($0) } }
        result.collapsedParentKeys = result.collapsedParentKeys.filter { key in known.contains { key.hasPrefix($0) } }
        result.shownSpaces = result.shownSpaces.filter { known.contains("\($0.key)\n") }
        result.spaceSelections = result.spaceSelections.filter { entry in known.contains { entry.key.hasPrefix($0) } }
        return result
    }

    /// Switches the sidebar to `ref` (`.local` is stored as nil). The same host is a no-op; another host clears the
    /// selected session, which belonged to the previous one.
    public mutating func selectHost(_ ref: HostRef) {
        let target: HostRef? = ref == .local ? nil : ref
        guard target != selectedHost else { return }
        selectedHost = target
        selection = nil
        history = SelectionHistory()
    }

    /// A client without This Mac (iOS): keeps a selected host that is in `hosts`, else shows the first one (clearing the
    /// session, as `selectHost`). So the shown host is always stored explicitly and collapse keys never key `local`.
    /// No hosts: nothing changes.
    public mutating func showFirstHostIfNeeded(among hosts: [HostRef]) {
        guard let first = hosts.first else { return }
        if let selectedHost, hosts.contains(selectedHost) { return }
        selectedHost = first
        selection = nil
        history = SelectionHistory()
    }

    // MARK: Navigation history (#367)

    private static func seed(session: SessionID?, project: ProjectID?) -> [SceneSelection] {
        if let session { return [.session(session)] }
        return project.map { [.project($0)] } ?? []
    }

    /// Back has somewhere to go: an earlier entry, or the shown entry itself when nothing is selected now.
    public var canGoBack: Bool { history.canGoBack || (history.current.map { $0 != selection } ?? false) }
    public var canGoForward: Bool { history.canGoForward }

    /// Shows the previous visited entry `isLive` accepts (a gone or archived session is skipped); with nothing selected,
    /// the shown entry itself. Records no visit. False when there is none.
    @discardableResult
    public mutating func goBack(isLive: (SceneSelection) -> Bool) -> Bool {
        if let current = history.current, current != selection, isLive(current) {
            selection = current
            return true
        }
        return move(-1, isLive: isLive)
    }

    /// As `goBack`, towards newer entries.
    @discardableResult
    public mutating func goForward(isLive: (SceneSelection) -> Bool) -> Bool { move(1, isLive: isLive) }

    private mutating func move(_ step: Int, isLive: (SceneSelection) -> Bool) -> Bool {
        var index = history.cursor + step
        while history.entries.indices.contains(index) {
            let entry = history.entries[index]
            if isLive(entry) {
                history.show(at: index)
                selection = entry
                return true
            }
            index += step
        }
        return false
    }

    /// `id` was archived: forgets it in the history, and when it is the shown session lands on the nearest earlier visited
    /// session `isLive` accepts, else on `project`'s page (the archived session's). True when the selection moved.
    @discardableResult
    public mutating func landAfterArchiving(_ id: SessionID, project: ProjectID, isLive: (SceneSelection) -> Bool) -> Bool {
        let wasShown = selectedSession == id
        history.retain { $0 != .session(id) }
        guard wasShown else { return false }
        var index = history.cursor
        while history.entries.indices.contains(index) {
            let entry = history.entries[index]
            if case .session = entry, isLive(entry) {
                history.show(at: index)
                selection = entry
                return true
            }
            index -= 1
        }
        selection = .project(project)
        return true
    }

    /// The session ⇧⌘[ / ⇧⌘] shows: `step` places after `current` in `order` (the sidebar's), wrapping; from none (or one
    /// the sidebar doesn't list) the first or last. Nil with nothing to move to.
    public static func cycledSession(from current: SessionID?, in order: [SessionID], step: Int) -> SessionID? {
        guard !order.isEmpty, order != [current].compactMap({ $0 }) else { return nil }
        guard let current, let index = order.firstIndex(of: current) else { return step > 0 ? order.first : order.last }
        return order[((index + step) % order.count + order.count) % order.count]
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
