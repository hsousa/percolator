import Foundation
import os
import PercolatorProtocol
internal import PercolatorStore

/// Something `StateStore.load()` skipped or set aside.
public struct StateIssue: Sendable, Equatable {
    public var file: String
    public var message: String
}

public enum StateError: Error, Equatable, Sendable {
    case unknownProject(ProjectID)
    case unknownSession(SessionID)
}

/// Daemon-owned metadata for projects and sessions, persisted in the daemon database (#1001: `project`, `session`,
/// `sidebar` rows, one JSON payload each). Projects, the sidebar, and a session's creation, deletion and status changes
/// commit before memory changes, so a failed write never leaves memory ahead of the database. Every other session change
/// is write-behind (#646): memory and the publish at once, the session's row at most `saveDelay` later, every dirty
/// session in one transaction; a crash loses at most that window, `flush` (daemon stop) loses nothing. Without a
/// database (newer schema, open failure: ADR 0026) it runs in memory only and never writes.
public actor StateStore {
    static let logger = Logger(subsystem: "dev.percolator.daemon", category: "state")

    /// The store's executor (#649): every database write is synchronous on the actor (a failed write must throw before
    /// memory changes, with no suspension for another call to slip in), so the actor runs on a queue of its own, never a
    /// cooperative-pool thread (`BlockingIO`).
    static let queueLabel = "dev.percolator.daemon.state"
    private let queue = DispatchSerialQueue(label: queueLabel, qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let paths: PercolatorPaths
    private let hub: EventHub
    /// nil: memory only (ADR 0026: a database this build can't use is never written).
    nonisolated let database: DaemonDatabase?
    private let recovered: Bool
    /// Why the stored projects aren't here (`Snapshot.databaseProblem`, #1515): from the open, or `load` finding project
    /// rows and none it could read. Fixed for the run.
    public private(set) var databaseProblem: DatabaseProblem?
    private var projectsByID: [ProjectID: Project] = [:]
    /// Workspaces whose session row this build can't read: every save of the project writes the field back, for the build
    /// that can, until this one opens a new workspace.
    private var unreadableWorkspaces: [ProjectID: SessionID] = [:]
    private var sessionsByID: [SessionID: Session] = [:] {
        didSet { reportShownSimulators() }
    }
    private var simulatorObserver: (observe: @Sendable (Set<String>) -> Void, last: Set<String>)?
    /// Mirrors `AccountStore`'s registry for snapshots; persisted there, not here.
    /// What clients see: the System accounts (`setSystemAccounts`), then the registered ones (`setAccounts`).
    public private(set) var accounts: [Account] = []
    private var storedAccounts: [Account] = []
    private var systemAccounts: [Account] = []
    /// Mirrors `AccountStore.defaultAccountIDs` (each provider's host-wide default; no entry is that provider's Default
    /// account) for snapshots.
    public private(set) var defaultAccountIDs: [ProviderID: AccountID] = [:]
    /// Claude's host-wide default (the only one before #221).
    public var defaultAccountID: AccountID? { defaultAccountIDs[.claude] }
    /// The `AccountStore` revision `accounts` and `defaultAccountIDs` came from (`setAccounts`).
    private var accountsRevision: UInt64 = 0
    /// Mirrors `HostCacheStore` for snapshots; persisted there, not here.
    public private(set) var usage: [AccountID: AccountUsage] = [:]
    /// Each provider's model catalog (`HostCacheStore` owns and persists them); a provider with none has no entry.
    public private(set) var modelCatalogs: [ProviderID: [ModelInfo]] = [:]
    /// Each provider's slash command names on this host (`HostCacheStore` owns and persists them; #197).
    public private(set) var slashCommands: [ProviderID: [String]] = [:]
    /// Each provider's slash command descriptions and hints (#269; probes and agent launches, `mergeSlashCommandDetails`);
    /// only commands with text, never persisted. A provider with none has no entry.
    public private(set) var slashCommandDetails: [ProviderID: [SlashCommandDetail]] = [:]
    /// Each provider's slash command usage (#824; `HostCacheStore` owns and persists it). A provider with none has no entry.
    public private(set) var slashCommandUsage: [ProviderID: [String: SlashCommandUse]] = [:]
    /// The watched volumes below `disk.lowSpace` at the low-space monitor's latest check (#806; `setLowSpaceVolumes`).
    /// Live state, never persisted: empty until the first check.
    public private(set) var lowSpaceVolumes: [DiskLowVolume] = []
    /// The agent providers this host knows and whether each can run (`setProviders`; computed by the daemon, never persisted).
    public private(set) var providers: [ProviderInfo] = []
    /// Whether the daemon has Full Disk Access (`FullDiskAccessProbe`); nil when this daemon doesn't probe (tests).
    public private(set) var fullDiskAccess: Bool?
    /// The merge queues ever used (`MergeQueue.publish`); the queue's own rows hold them.
    private(set) var mergeQueues: [ProjectID: ProjectMergeQueue] = [:]
    /// The UI-test VM images (`VMImageSetup`); nil until it learns something. Never persisted.
    public private(set) var vmImage: VMImageState?
    /// Set only by `setProjectClones`.
    var projectClones: [ProjectClone] = []
    /// The host's settings (`HostSettingsService`); nil when this daemon runs none (tests).
    public private(set) var hostSettings: HostSettings?
    /// The restart/quit waiting for idle agents (`DaemonDrainer`, #494); live, never persisted.
    public private(set) var drain: DaemonDrain?
    /// The `DeviceStore` revision last published (`setDevices`).
    private var devicesRevision = 0
    /// The stored sidebar layout (`sidebar` row, #304): manual order and sort modes, normalised but never sorted.
    /// Clients and `projects` see `sidebar` (the effective layout).
    private var sidebarLayout = SidebarLayout.empty
    /// The `sidebar` row as last read or written: unlike `sidebarLayout` it still names projects that failed to load, so
    /// `ensureSpace` and `addProject` add to it. Nil while the row is unreadable (it stays in place until an op replaces it).
    private var storedSidebar: SidebarLayout?
    /// The effective layout as last published or loaded, to tell whether a change moved anything.
    private var lastPublished = SidebarLayout.empty

    /// How long a session's quiet changes are held after one of its upserts goes out (#630). A store made with `.zero`
    /// publishes every upsert at once (tests that count publishes).
    public static let defaultUpsertWindow: Duration = .milliseconds(75)
    private let clock: any Clock<Duration>
    private let upsertWindow: Duration
    /// Per session with an open window: its last published upsert in `edge(of:)` terms, and the newest upsert held
    /// since (nil: none).
    private var upsertWindows: [SessionID: UpsertWindow] = [:]
    /// Window ends handled so far (tests wait on it).
    private(set) var upsertWindowEnds = 0

    private struct UpsertWindow {
        var edge: Session
        var held: Session?
    }

    /// How long a write-behind session change may stay unwritten (#646): the first change while nothing is dirty
    /// schedules one write that much later, carrying every change made by then (a throttle, not a resetting debounce, so
    /// steady changes still land): at most one deferred transaction per `saveDelay`.
    public static let defaultSaveDelay: Duration = .seconds(2)
    private let saveDelay: Duration
    /// Sessions whose row lacks a change memory holds; an immediate write of one takes it out.
    private var dirtySessions: Set<SessionID> = []
    /// The deferred write's timer while any session is dirty (cancelled when `flush` takes the changes first), and its
    /// token: a timer that woke after it was cancelled and replaced finds another token and does nothing.
    private var saveTimer: Task<Void, Never>?
    private(set) var saveTimerToken: UInt64 = 0
    /// Deferred writes failed in a row: each doubles the retry delay, up to `maxRetryDoublings`.
    private var failureStreak = 0
    private static let maxRetryDoublings = 5
    /// Set by `close` (daemon stop): no deferred write is scheduled or retried, as another daemon may own the home next.
    private var closed = false
    /// Deferred writes committed, deferred checks run, deferred writes failed (tests wait on them).
    private(set) var deferredSaves = 0
    private(set) var deferredSaveChecks = 0
    private(set) var deferredSaveFailures = 0

    /// `database` nil: memory only. The daemon opens one database for every store (`DaemonDatabaseOpening`). `recovered`:
    /// the open restored a backup or started empty, so missing rows say nothing about a folder: `load` sweeps none.
    init(
        paths: PercolatorPaths, hub: EventHub, database: DaemonDatabase?, recovered: Bool = false,
        databaseProblem: DatabaseProblem? = nil, clock: any Clock<Duration> = ContinuousClock(), upsertWindow: Duration = StateStore.defaultUpsertWindow,
        saveDelay: Duration = StateStore.defaultSaveDelay
    ) {
        self.paths = paths
        self.hub = hub
        self.database = database
        self.recovered = recovered
        self.databaseProblem = databaseProblem
        self.clock = clock
        self.upsertWindow = upsertWindow
        self.saveDelay = saveDelay
    }

    /// Tests: opens (creating) `paths.databaseFile` itself, a pool of its own (no recovery); memory only when that fails.
    /// The daemon never uses it: one shared database (`PercolatorStore/AGENTS.md`).
    init(
        paths: PercolatorPaths, hub: EventHub, clock: any Clock<Duration> = ContinuousClock(),
        upsertWindow: Duration = StateStore.defaultUpsertWindow, saveDelay: Duration = StateStore.defaultSaveDelay
    ) {
        var database: DaemonDatabase?
        do {
            try paths.createRoot()
            database = try DaemonDatabase.open(at: paths.databaseFile)
        } catch {
            Self.logger.error("State memory only: \(error.localizedDescription, privacy: .public)")
        }
        self.init(paths: paths, hub: hub, database: database, clock: clock, upsertWindow: upsertWindow, saveDelay: saveDelay)
    }

    /// Writes every unwritten session change now (start of daemon stop, tests). A failed write is retried like a
    /// deferred one.
    public func flush() {
        guard !dirtySessions.isEmpty else { return }
        saveDeferred()
    }

    /// `flush`, then never schedule or retry a deferred write again (end of daemon stop, before its lock goes): a later
    /// change stays in memory only.
    public func close() {
        closed = true
        flush()
        saveTimer?.cancel()
        saveTimer = nil
    }

    /// 1 while a deferred write is scheduled, else 0 (tests: each is one sleeper on `clock`).
    var pendingSaves: Int { saveTimer == nil ? 0 : 1 }

    /// Loads every readable project and session. A row that doesn't decode is skipped and left in place (logged, in the
    /// issues); it never stops the rest from loading. Then sweeps what no project owns: `removed-projects/` (a removal cut
    /// short) and `projects/<id>/` folders without a project row (#1001: an older daemon's files, a crash between a
    /// removal's commit and its folder delete). Memory only: nothing loaded, nothing swept.
    @discardableResult
    public func load() throws -> [StateIssue] {
        var issues: [StateIssue] = []
        guard let database else {
            issues.append(StateIssue(file: "database", message: "Memory only: projects and sessions aren't saved this run"))
            logIssues(issues)
            finishSidebarLoad()
            return issues
        }
        sweepRemovedProjects()
        let (projectRows, sessionRows, sidebarRow) = try database.read { tx in
            (try tx.projects(), try tx.sessions(), try tx.sidebar())
        }
        let decoder = PercolatorJSON.decoder()
        func decode<T: Decodable>(_ type: T.Type, _ data: Data, _ what: String) -> T? {
            do {
                return try decoder.decode(type, from: data)
            } catch {
                issues.append(StateIssue(file: what, message: "Unreadable (\(error.localizedDescription)); skipped"))
                return nil
            }
        }
        if let sidebarRow {
            if let layout = decode(SidebarLayout.self, sidebarRow, "sidebar") {
                sidebarLayout = layout
                storedSidebar = layout
            }
        } else {
            storedSidebar = .empty
        }
        for row in projectRows {
            guard var project = decode(Project.self, row.json, "project \(row.id)") else { continue }
            guard project.id.description == row.id else {
                issues.append(StateIssue(file: "project \(row.id)", message: "Skipped: its payload names project \(project.id)"))
                continue
            }
            guard PercolatorPaths.isSafeFileName(project.id.local) else {
                // Its ID names directories under the root; a hand-edited one could point anywhere.
                issues.append(StateIssue(file: "project \(row.id)", message: "Skipped: project id \(project.id) is not a safe file name"))
                continue
            }
            // A hand-edited list goes out to clients: hold it to what a launch's report would store (#197).
            project.slashCommands = project.slashCommands.flatMap(Self.sanitizedSlashCommands)
            // Derived: a hand-edited row can't set it (ProjectSettingsService computes it after load).
            project.settings = nil
            projectsByID[project.id] = project
            removeLogFiles(of: project.id)
            // Every stored project has its folder (`save`), even after it was deleted by hand.
            try? FileManager.default.createDirectory(at: paths.projectDirectory(project.id), withIntermediateDirectories: true)
        }
        if !projectRows.isEmpty, projectsByID.isEmpty { databaseProblem = DatabaseProblem(reason: .unreadable) }
        var unreadableSessions: Set<String> = []
        for row in sessionRows {
            guard let session = decode(Session.self, row.json, "session \(row.id)") else {
                unreadableSessions.insert(row.id)
                continue
            }
            guard session.id.description == row.id, session.projectID.description == row.projectID else {
                issues.append(StateIssue(file: "session \(row.id)", message: "Skipped: its payload names session \(session.id) of \(session.projectID)"))
                continue
            }
            guard projectsByID[session.projectID] != nil else {
                issues.append(StateIssue(file: "session \(row.id)", message: "Skipped: its project didn't load"))
                continue
            }
            // #475: a preview tab the layout doesn't place, or a preview surface without its tab, is dropped.
            // #893 (ADR 0020): a retired Home tab (an older daemon's project home) is dropped.
            // #1416: likewise a panel tab.
            var loaded = PanelTabs.loaded(PreviewTabs.loaded(session))
            loaded.layout = loaded.layout?.droppingRetiredHome()
            sessionsByID[session.id] = loaded
        }
        settleWorkspaces(unreadableSessions: unreadableSessions)
        if !recovered { sweepUnownedProjectFolders(owned: Set(projectRows.compactMap { ProjectID(string: $0.id)?.local })) }
        logIssues(issues)
        finishSidebarLoad()
        return issues
    }

    /// Normalises the loaded layout once projects and sessions are known (never sorts) and records it as published.
    private func finishSidebarLoad() {
        sidebarLayout = normalizedSidebar()
        lastPublished = sidebar
    }

    /// Gives a layout without spaces its first one (#1579, ADR 0060) and stores it, so its id lasts. Startup, after `load`.
    /// Stores the row as it was read plus the space: normalised, it would lose the places of projects that failed to
    /// load. An unreadable row is left alone and a failed write is only logged: the space is then made anew next time.
    func ensureSpace(host: HostID) {
        guard sidebarLayout.spaces.isEmpty else { return }
        let first = SidebarSpace(id: SpaceID(host: host), name: SidebarSpace.defaultName, color: .blue)
        if var stored = storedSidebar {
            stored.spaces = [first]
            storedSidebar = stored
            do {
                let row = try Self.encode(stored)
                try write { try $0.setSidebar(row) }
            } catch {
                Self.logger.error("Couldn't store the first space: \(error.localizedDescription, privacy: .public)")
            }
        }
        sidebarLayout.spaces = [first]
        finishSidebarLoad()
    }

    /// Providers a project keeps a slash command list for; a hand-edited row's further ones are dropped on load.
    static let maxSlashCommandProviders = 16

    /// A project's per-provider lists held to what a launch's report would store: each list sanitized, a provider left
    /// with none dropped, at most `maxSlashCommandProviders` kept (Claude first, then by id); nil when nothing is left.
    static func sanitizedSlashCommands(_ lists: [ProviderID: [String]]) -> [ProviderID: [String]]? {
        let kept = lists.mapValues(SlashCommandList.sanitized).filter { !$0.value.isEmpty }.cappedClaudeFirst(maxSlashCommandProviders)
        return kept.isEmpty ? nil : kept
    }

    private func logIssues(_ issues: [StateIssue]) {
        for issue in issues {
            Self.logger.warning("\(issue.file, privacy: .public): \(issue.message, privacy: .public)")
        }
    }

    /// Deletes every `projects/<name>/` folder no project row names, and the pre-database `sidebar.json`. Best effort.
    private func sweepUnownedProjectFolders(owned: Set<String>) {
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: paths.root.appending(path: "sidebar.json"))
        guard let names = try? fileManager.contentsOfDirectory(atPath: paths.projectsRoot.path) else { return }
        for name in names where !owned.contains(name) {
            let folder = paths.projectsRoot.appending(path: name, directoryHint: .isDirectory)
            do {
                try fileManager.removeItem(at: folder)
            } catch {
                Self.logger.error("Couldn't delete \(folder.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Projects in the effective sidebar order (top level and group members, flattened).
    public var projects: [Project] {
        sidebar.projectIDs.compactMap { projectsByID[$0] }
    }

    /// The effective sidebar layout: stored order with unknown ids dropped, new projects and sessions appended and the sort
    /// modes applied (`SidebarLayout.effective`).
    public var sidebar: SidebarLayout {
        sidebarLayout.effective(projects: Array(projectsByID.values), sessions: Array(sessionsByID.values))
    }

    private func normalizedSidebar() -> SidebarLayout {
        SidebarStore.normalized(sidebarLayout, projects: Array(projectsByID.values), sessions: Array(sessionsByID.values))
    }

    /// Applies the ops in order to the normalised stored layout, atomically: any invalid op (`notFound` / `invalidRequest`),
    /// or a failed write, leaves layout, file and events untouched. Persists when the stored layout changed and publishes
    /// `sidebar` when the effective one did. Returns the effective layout.
    @discardableResult
    public func applySidebar(_ ops: [SidebarOp]) throws -> SidebarLayout {
        guard ops.count <= SidebarApplyParams.maxOps else {
            throw ProtocolError(code: .invalidRequest, message: "At most \(SidebarApplyParams.maxOps) sidebar ops per request")
        }
        let base = normalizedSidebar()
        var layout = base
        for op in ops { try SidebarStore.apply(op, to: &layout, projects: projectsByID, sessions: sessionsByID) }
        if layout != base {
            let row = try Self.encode(layout)
            try write { try $0.setSidebar(row) }
            sidebarLayout = layout
            storedSidebar = layout
        }
        publishSidebarIfChanged()
        return sidebar
    }

    /// Publishes `sidebar` when the effective layout differs from the last one published.
    private func publishSidebarIfChanged() {
        let effective = sidebar
        guard effective != lastPublished else { return }
        lastPublished = effective
        publish(.sidebar(effective))
    }

    public func project(_ id: ProjectID) -> Project? {
        projectsByID[id]
    }

    public func session(_ id: SessionID) -> Session? {
        sessionsByID[id]
    }

    /// The sessions `session.spawn`ed by `parent` that are still attached to it (#699).
    public func children(of parent: SessionID) -> [Session] {
        sessionsByID.values.filter { $0.parentID == parent }
    }

    /// Unarchived sessions other than `excluded` whose spawn plan waits for the person (#1069).
    public func pendingPlanCount(excluding excluded: SessionID) -> Int {
        sessionsByID.values.filter { $0.id != excluded && $0.status != .archived && $0.plan?.isPending == true }.count
    }

    public func session(containingAgent id: AgentID) -> Session? {
        sessionsByID.values.first { $0.agents.contains { $0.id == id } }
    }

    /// The session `id` belongs to, open or closed (`Session.ownedAgents`): who owns its conversation, queue and files.
    public func session(owningAgent id: AgentID) -> Session? {
        sessionsByID.values.first { $0.ownedAgents.contains { $0.id == id } }
    }

    public func session(containingTerminal id: TerminalID) -> Session? {
        sessionsByID.values.first { $0.terminals.contains { $0.id == id } }
    }

    public func session(containingBrowserTab id: BrowserTabID) -> Session? {
        sessionsByID.values.first { $0.browserTabs?.contains { $0.id == id } == true }
    }

    func session(containingSimulatorTab id: SimulatorTabID) -> Session? {
        sessionsByID.values.first { $0.simulatorTabs?.contains { $0.id == id } == true }
    }

    /// The devices a simulator tab of any unarchived session shows (#1018).
    var shownSimulatorUDIDs: Set<String> {
        Set(sessionsByID.values.filter { $0.status != .archived }.flatMap { ($0.simulatorTabs ?? []).compactMap(\.udid) })
    }

    /// Calls `observe` with `shownSimulatorUDIDs` now and, before the changing call returns, whenever it changes.
    func observeShownSimulators(_ observe: @escaping @Sendable (Set<String>) -> Void) {
        let shown = shownSimulatorUDIDs
        simulatorObserver = (observe, shown)
        observe(shown)
    }

    private func reportShownSimulators() {
        guard let observer = simulatorObserver else { return }
        let shown = shownSimulatorUDIDs
        guard shown != observer.last else { return }
        simulatorObserver?.last = shown
        observer.observe(shown)
    }

    /// Every session's id, unordered.
    var sessionIDs: [SessionID] { Array(sessionsByID.keys) }

    /// Creation order; sessions created within the same instant (or read from older whole-second files) fall back to id.
    private static func createdFirst(_ lhs: Session, _ rhs: Session) -> Bool {
        lhs.createdAt == rhs.createdAt ? lhs.id.description < rhs.id.description : lhs.createdAt < rhs.createdAt
    }

    /// Every project's live sessions on a work item (`Sequence.onWorkItems`).
    var sessionsOnWorkItems: [Session] { sessionsByID.values.onWorkItems }

    /// Every project's sessions, archived ones too, in no order.
    var allSessions: [Session] { Array(sessionsByID.values) }

    public func sessions(in projectID: ProjectID) -> [Session] {
        sessionsByID.values.filter { $0.projectID == projectID }.sorted(by: Self.createdFirst)
    }

    public var snapshot: Snapshot {
        Snapshot(
            projects: projects, sessions: sessionsByID.values.sorted(by: Self.createdFirst), accounts: accounts,
            usage: usage, providers: providers, modelCatalogs: modelCatalogs, sidebar: sidebar,
            defaultAccountID: defaultAccountID, defaultAccountIDs: defaultAccountIDs, slashCommands: slashCommands,
            fullDiskAccess: fullDiskAccess, slashCommandDetails: slashCommandDetails, hostSettings: hostSettings, drain: drain,
            slashCommandUsage: slashCommandUsage, lowSpaceVolumes: lowSpaceVolumes, vmImage: vmImage,
            databaseProblem: databaseProblem, mergeQueues: mergeQueues.values.sorted { $0.projectID.description < $1.projectID.description }, projectClones: projectClones
        )
    }

    func hasMergeQueue(_ id: ProjectID) -> Bool { mergeQueues[id] != nil }

    /// Records a project's merge queue as clients see it and publishes it, only when it changed (#1591).
    func setMergeQueue(_ queue: ProjectMergeQueue) {
        guard projectsByID[queue.projectID] != nil, mergeQueues[queue.projectID] != queue else { return }
        mergeQueues[queue.projectID] = queue
        publish(.mergeQueueUpdated(queue))
    }

    /// Replaces the low-space list and publishes it (`disk.lowSpaceState`) when it changed; an unchanged list sends nothing.
    func setLowSpaceVolumes(_ volumes: [DiskLowVolume]) {
        guard volumes != lowSpaceVolumes else { return }
        lowSpaceVolumes = volumes
        publish(.diskLowSpaceState(DiskLowSpaceState(volumes: volumes)))
    }

    /// Commits the project's row, its folder made first: the stores below it (attachments, scrollback, turn and queue
    /// logs) only write under an existing one, so a removed project's is never recreated. A folder left by a failed
    /// commit is unowned (swept at load).
    private func save(_ project: Project, sidebar: SidebarLayout? = nil) throws {
        let row = try row(of: project)
        let stored = sidebar.flatMap(storedSidebar(placing:))
        let sidebarRow = try stored.map { try Self.encode($0) }
        try FileManager.default.createDirectory(at: paths.projectDirectory(project.id), withIntermediateDirectories: true)
        try write { tx in
            try tx.upsertProject(row)
            if let sidebarRow { try tx.setSidebar(sidebarRow) }
        }
        projectsByID[project.id] = project
        if let sidebar { sidebarLayout = sidebar }
        if let stored { storedSidebar = stored }
    }

    /// The stored row plus the top-level projects of `layout` it doesn't name yet, in their spaces; nil when the row is
    /// unreadable.
    private func storedSidebar(placing layout: SidebarLayout) -> SidebarLayout? {
        guard var stored = storedSidebar else { return nil }
        let named = Set(stored.projectIDs)
        for case .project(let id) in layout.entries where !named.contains(id) {
            stored.entries.append(.project(id))
            stored.projectSpaces[id] = layout.projectSpaces[id]
        }
        return stored
    }

    /// Commits `session`'s row now, then stores it (creation, status changes, `durable`).
    private func save(_ session: Session) throws {
        guard projectsByID[session.projectID] != nil else { throw StateError.unknownProject(session.projectID) }
        let row = try Self.row(of: session)
        try write { try $0.upsertSession(row) }
        markClean([session.id])
        sessionsByID[session.id] = session
    }

    /// Stores a changed session: a lifecycle change (into or out of `.creating`, which `reconcile` drops after a crash,
    /// `.archived` or `.missing`) is saved at once, anything else write-behind (#646), the idle/running/waiting flips of
    /// every agent turn included.
    private func persist(_ updated: Session, from current: Session) throws {
        let lifecycle: Set<SessionStatus> = [.creating, .archived, .missing]
        if updated.status != current.status, lifecycle.contains(updated.status) || lifecycle.contains(current.status) {
            return try save(updated)
        }
        guard projectsByID[updated.projectID] != nil else { throw StateError.unknownProject(updated.projectID) }
        sessionsByID[updated.id] = updated
        markDirty(updated.id)
    }

    /// The project's row: `settings` is derived (ProjectSettingsService recomputes it), never stored; legacy
    /// tint/agentDefaults stay until migration clears them (#248).
    private func row(of project: Project) throws -> StoredProject {
        var stored = project
        if stored.workspaceSessionID == nil { stored.workspaceSessionID = unreadableWorkspaces[project.id] }
        stored.settings = nil
        let json = try Self.encode(stored, userInfo: [.persistsLegacyProjectSettings: true])
        return StoredProject(id: project.id.description, json: json)
    }

    /// The session's row: `git` (GitStatusService recomputes it) and browser tabs' live fields (#319) are derived, never
    /// stored; spawn requests are (#699).
    private static func row(of session: Session) throws -> StoredSession {
        var stored = session
        stored.git = nil
        stored.browserTabs = stored.browserTabs?.map(\.withoutLive)
        let json = try encode(stored, userInfo: [.persistsSpawnRequests: true])
        return StoredSession(id: session.id.description, projectID: session.projectID.description, json: json)
    }

    /// Marks the session's row stale and schedules the deferred write `delay` from now (default `saveDelay`) unless one
    /// is pending or the store is closed (or memory only).
    private func markDirty(_ id: SessionID, after delay: Duration? = nil) {
        guard database != nil else { return }
        dirtySessions.insert(id)
        scheduleSave(after: delay)
    }

    /// The sessions' rows hold every change memory has (an immediate write, a delete); the timer goes once nothing is
    /// left dirty.
    private func markClean(_ ids: some Sequence<SessionID>) {
        dirtySessions.subtract(ids)
        guard dirtySessions.isEmpty else { return }
        saveTimer?.cancel()
        saveTimer = nil
    }

    private func scheduleSave(after delay: Duration? = nil) {
        guard !closed, saveTimer == nil, !dirtySessions.isEmpty else { return }
        let (clock, delay) = (clock, delay ?? saveDelay)
        saveTimerToken += 1
        let token = saveTimerToken
        saveTimer = Task { [weak self] in
            do { try await clock.sleep(for: delay) } catch { return }
            await self?.runDeferredSave(token)
        }
    }

    /// Internal for tests: a stale token (a timer that woke after being replaced) does nothing.
    func runDeferredSave(_ token: UInt64) {
        defer { deferredSaveChecks += 1 }
        guard token == saveTimerToken, saveTimer != nil else { return }
        saveTimer = nil
        saveDeferred()
    }

    /// Commits every dirty session's row in one transaction (encoding only those). A session that doesn't encode is
    /// logged and left out (its next change tries again), never holding back the rest. A failed commit keeps them all
    /// dirty and is tried again later, the delay doubling with each failure in a row (`saveDelay` x 2...32), unless the
    /// store is closed.
    private func saveDeferred() {
        saveTimer?.cancel()
        saveTimer = nil
        // Every dirty id is in memory: a removal takes its ids out (`markClean`).
        let dirty = dirtySessions.compactMap { sessionsByID[$0] }
        let rows = dirty.compactMap { session -> StoredSession? in
            do {
                return try Self.row(of: session)
            } catch {
                Self.logger.error("Couldn't encode session \(session.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
        do {
            try write { tx in
                for row in rows { try tx.upsertSession(row) }
            }
            dirtySessions = []
            deferredSaves += 1
            failureStreak = 0
        } catch {
            Self.logger.error("Couldn't save \(dirty.count) sessions: \(error.localizedDescription, privacy: .public)")
            deferredSaveFailures += 1
            failureStreak = min(failureStreak + 1, Self.maxRetryDoublings)
            scheduleSave(after: saveDelay * (1 << failureStreak))
        }
    }

    /// Sets the session's derived git summary in memory and publishes the session when it changed (returning it; nil
    /// when unchanged). Never writes a file. A value for an archived or missing session is ignored (nil, no publish), so
    /// a computation that finished after the archive can't bring `git` back.
    @discardableResult
    public func setGit(_ id: SessionID, _ git: GitSummary?, adjust: (@Sendable (inout GitSummary) -> Void)? = nil) throws -> Session? {
        guard var session = sessionsByID[id] else { throw StateError.unknownSession(id) }
        if git != nil, session.status == .archived || session.status == .missing { return nil }
        // `adjust` runs in this turn (#728: +/− from the newest Diff summary), so no other writer comes in between.
        var git = git
        if let adjust, git != nil { adjust(&git!) }
        guard session.git != git else { return nil }
        session.git = git
        sessionsByID[id] = session
        publishUpsert(session, cause: "setGit")
        return session
    }

    /// Changes the session's published `git` in this turn (#728: +/− from a Diff publish) and publishes it when it
    /// changed. Nil (nothing published) without a summary, for an unknown session, or when nothing changed.
    @discardableResult
    public func updateGit(_ id: SessionID, _ change: @Sendable (inout GitSummary) -> Void) -> Session? {
        guard let current = sessionsByID[id]?.git else { return nil }
        var git = current
        change(&git)
        return (try? setGit(id, git)) ?? nil
    }

    /// Sets the project's derived settings (`ProjectSettingsService`) in memory and publishes the project when they changed
    /// (true). Never writes a file. Unknown project: false.
    @discardableResult
    public func setSettings(_ id: ProjectID, _ settings: ProjectSettings?) -> Bool {
        guard var project = projectsByID[id], project.settings != settings else { return false }
        let current = project
        project.settings = settings
        projectsByID[id] = project
        publishProject(project, was: current)
        return true
    }

    /// Sets the project's live worktree pool counts (#750) in memory and publishes the project when they changed (true).
    /// Never writes a file (`Project.encode` leaves them out of its row). Unknown project: false.
    @discardableResult
    public func setWorktreePool(_ id: ProjectID, _ counts: WorktreePoolCounts?) -> Bool {
        guard var project = projectsByID[id], project.worktreePool != counts else { return false }
        let current = project
        project.worktreePool = counts
        projectsByID[id] = project
        publishProject(project, was: current)
        return true
    }

    /// Sets the project's live remotes (#1411) in memory and publishes the project when they changed (true). Never
    /// writes the row (`Project.encode` leaves them out). Unknown project: false.
    @discardableResult
    public func setRemotes(_ id: ProjectID, _ remotes: [GitRemote]?) -> Bool {
        guard var project = projectsByID[id], project.remotes != remotes else { return false }
        let current = project
        project.remotes = remotes
        projectsByID[id] = project
        publishProject(project, was: current)
        return true
    }

    /// The project already registered at `path`, or the one `make` builds, saved and published.
    /// Check and insert happen in one actor turn, so concurrent adds of a path can't duplicate it.
    @discardableResult
    public func addProject(at path: String, space: SpaceID? = nil, make: @Sendable () -> Project) throws -> Project {
        if let existing = projectsByID.values.first(where: { $0.path == path }) {
            return existing
        }
        let project = make()
        // Placed in the same write as the project, so it never shows (or stays) in another space.
        var placed: SidebarLayout?
        if let space, sidebarLayout.spaces.contains(where: { $0.id == space }) {
            var layout = normalizedSidebar()
            layout.entries.append(.project(project.id))
            layout.projectSpaces[project.id] = space
            placed = layout
        }
        try save(project, sidebar: placed)
        publishProject(project, was: nil)
        publishSidebarIfChanged()
        return project
    }

    /// Applies `mutate` to the stored project, then persists and publishes it unless nothing changed.
    @discardableResult
    public func updateProject(_ id: ProjectID, _ mutate: @Sendable (inout Project) -> Void) throws -> Project {
        guard let current = projectsByID[id] else { throw StateError.unknownProject(id) }
        var updated = current
        mutate(&updated)
        // Only `setSettings` changes the derived settings, only `setWorktreePool` the live counts, only `setRemotes` the remotes.
        updated.settings = current.settings
        updated.worktreePool = current.worktreePool
        updated.remotes = current.remotes
        guard updated != current else { return current }
        try save(updated)
        publishProject(updated, was: current)
        publishSidebarIfChanged()
        return updated
    }

    /// Forgets the project and every session of it (archived ones too) and deletes `projects/<id>/` (terminal
    /// scrollback, turn, task and queue logs). The commit point is one transaction deleting its row (its sessions
    /// cascade) and writing the pruned sidebar: a failure leaves the project loaded, stored and removable again. The
    /// folder goes after it, best effort (`load` sweeps a folder no project row names). Publishes `project.removed`, then
    /// `sidebar`.
    public func removeProject(_ id: ProjectID) throws {
        guard projectsByID[id] != nil else { throw StateError.unknownProject(id) }
        let pruned = SidebarStore.pruning(id, from: sidebarLayout)
        let sidebarRow = pruned != sidebarLayout ? try Self.encode(pruned) : nil
        try write { tx in
            try tx.deleteProject(id: id.description)
            if let sidebarRow { try tx.setSidebar(sidebarRow) }
        }
        let directory = paths.projectDirectory(id)
        if FileManager.default.fileExists(atPath: directory.path) {
            do {
                try FileManager.default.removeItem(at: directory)
            } catch {
                Self.logger.error("Couldn't delete \(directory.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        projectsByID[id] = nil
        mergeQueues[id] = nil
        let removed = Set(sessionsByID.values.filter { $0.projectID == id }.map(\.id))
        sessionsByID = sessionsByID.filter { $0.value.projectID != id }
        markClean(removed)
        sidebarLayout = pruned
        if sidebarRow != nil { storedSidebar = pruned }
        publish(.projectRemoved(ProjectRemoved(projectID: id)))
        upsertWindows = upsertWindows.filter { $0.value.edge.projectID != id }
        publishSidebarIfChanged()
    }

    /// Deletes the pre-database `removed-projects/` (a file-era removal cut short). Best effort.
    private func sweepRemovedProjects() {
        let removed = paths.root.appending(path: "removed-projects", directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: removed.path) else { return }
        do {
            try FileManager.default.removeItem(at: removed)
        } catch {
            Self.logger.error("Couldn't delete \(removed.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Deletes the project's file-era prompt queue and task logs (#1002: they are database rows now). Best effort.
    private func removeLogFiles(of id: ProjectID) {
        for name in ["queue", "tasks"] {
            let folder = paths.projectDirectory(id).appending(path: name, directoryHint: .isDirectory)
            guard FileManager.default.fileExists(atPath: folder.path) else { continue }
            do {
                try FileManager.default.removeItem(at: folder)
            } catch {
                Self.logger.error("Couldn't delete \(folder.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Applies `mutate` and sets the derived `settings` together (`ProjectSettingsService.update`): persists when anything
    /// but `settings` changed (the file never holds `settings`), and publishes one `project.upserted` carrying both when
    /// anything changed (true).
    @discardableResult
    func updateProject(_ id: ProjectID, settings: ProjectSettings?, _ mutate: @Sendable (inout Project) -> Void) throws -> Bool {
        guard let current = projectsByID[id] else { throw StateError.unknownProject(id) }
        var updated = current
        mutate(&updated)
        updated.settings = current.settings
        updated.worktreePool = current.worktreePool
        updated.remotes = current.remotes
        let persisted = updated != current
        if persisted { try save(updated) }
        updated.settings = settings
        guard persisted || settings != current.settings else { return false }
        projectsByID[id] = updated
        publishProject(updated, was: current)
        if persisted { publishSidebarIfChanged() }
        return true
    }

    /// Stores `project` and its workspace in one transaction (`+Workspace`), then publishes them, the project first: clients
    /// never see the session without knowing what it is.
    func commit(_ project: Project, workspace session: Session, cause: String) throws {
        let (projectRow, sessionRow) = (try row(of: project), try Self.row(of: session))
        try write { tx in
            try tx.upsertProject(projectRow)
            try tx.upsertSession(sessionRow)
        }
        markClean([session.id])
        let current = projectsByID[project.id]
        projectsByID[project.id] = project
        sessionsByID[session.id] = session
        publishProject(project, was: current)
        publishUpsert(session, cause: cause)
        publishSidebarIfChanged()
    }

    /// At load: a `workspaceSessionID` that names no live root session of its project is cleared, in the row too (an
    /// unarchived session never becomes the workspace again). One naming a row this build can't read is cleared in memory
    /// only (`unreadableWorkspaces`). A workspace whose name drifted takes its project's.
    private func settleWorkspaces(unreadableSessions: Set<String>) {
        for var project in projectsByID.values {
            guard let id = project.workspaceSessionID else { continue }
            if var session = workspace(of: project), session.projectID == project.id, session.workspace == .root {
                guard session.name != project.name else { continue }
                session.name = project.name
                sessionsByID[id] = session
                settle("workspace \(id)") { try save(session) }
            } else {
                project.workspaceSessionID = nil
                projectsByID[project.id] = project
                if unreadableSessions.contains(id.description) {
                    unreadableWorkspaces[project.id] = id
                } else {
                    settle("project \(project.id)") { try save(project) }
                }
            }
        }
    }

    func hasUnreadableWorkspace(_ id: ProjectID) -> Bool { unreadableWorkspaces[id] != nil }

    private func settle(_ what: String, _ save: () throws -> Void) {
        do { try save() } catch {
            Self.logger.error("Couldn't save \(what, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Stores and publishes `session` with `createdAt` cut to wire precision (ms), so its order among sessions created
    /// within one millisecond is the same live, after a reload and on clients.
    public func insert(_ session: Session) throws {
        var session = session
        session.createdAt = PercolatorJSON.wirePrecision(session.createdAt)
        try save(session)
        publishUpsert(session, cause: "insert")
        publishSidebarIfChanged()
    }

    /// Deletes a session that never finished being created (#667: its workspace couldn't be made), so nothing of it stays
    /// on disk or in clients. Publishes `session.removed`, then `sidebar` when the layout changed. Nothing else may call
    /// it: every other session ends archived. Dropped from memory and clients whatever the write does (it is usually the
    /// cleanup of a failed write): a row left behind is still `.creating`, which the next start's `reconcile` drops.
    public func removeSession(_ id: SessionID) throws {
        guard let session = sessionsByID[id] else { throw StateError.unknownSession(id) }
        do {
            try write { try $0.deleteSession(id: id.description) }
        } catch {
            Self.logger.error("Couldn't save removing session \(id, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
        markClean([id])
        sessionsByID[id] = nil
        publish(.sessionRemoved(SessionRemoved(sessionID: id, projectID: session.projectID)))
        upsertWindows[id] = nil
        publishSidebarIfChanged()
    }

    /// Applies `mutate` to the current stored session, then persists and publishes it unless nothing changed. `durable`
    /// writes at once and throws a failed write (a caller that undoes an outside effect when the save fails); else
    /// `persist` decides (#646).
    @discardableResult
    public func updateSession(
        _ id: SessionID, durable: Bool = false, fileID: StaticString = #fileID, function: StaticString = #function,
        _ mutate: @Sendable (inout Session) -> Void
    ) throws -> Session {
        guard let current = sessionsByID[id] else { throw StateError.unknownSession(id) }
        var updated = current
        mutate(&updated)
        updated.endBrowserDriving()
        if let layout = updated.layout { updated.layout = layout.reconciled(from: current, to: updated) }
        guard updated != current else { return current }
        if durable { try save(updated) } else { try persist(updated, from: current) }
        publishUpsert(updated, cause: "\(fileID) \(function)")
        return updated
    }

    /// Sets one agent's context usage (#630) to what `usage` makes of the stored agent and publishes `agent.context`
    /// instead of `session.upserted`: it ticks with every reply. Write-behind like any quiet change (#646); its next upsert
    /// and every Welcome carry it. Nil, an equal value, an archived session or an agent it doesn't have: nothing happens.
    @discardableResult
    public func updateAgentContext(
        _ id: SessionID, agent agentID: AgentID, _ usage: (Agent) -> ContextUsage?
    ) throws -> Session {
        guard var session = sessionsByID[id] else { throw StateError.unknownSession(id) }
        guard session.status != .archived, let index = session.agents.firstIndex(where: { $0.id == agentID }) else { return session }
        guard let next = usage(session.agents[index]), next != session.agents[index].context else { return session }
        session.agents[index].context = next
        sessionsByID[id] = session
        markDirty(id)
        publish(.agentContext(AgentContext(sessionID: id, agentID: agentID, context: next)))
        return session
    }

    /// Applies layout operations in order on top of the session's effective layout, then persists and publishes the
    /// session once. All or nothing: an op that fails leaves the stored layout untouched.
    /// `byAgent`: `invalidRequest` when it would close a browser or simulator tab with unsent notes (#1644, #1648), `browserHeld`
    /// for a browser tab the person holds (#1680).
    @discardableResult
    public func applyLayout(_ ops: [LayoutOp], to id: SessionID, byAgent: Bool = false) throws -> Session {
        guard let current = sessionsByID[id] else { throw StateError.unknownSession(id) }
        var updated = current
        var layout = current.effectiveLayout
        for op in ops { layout = try LayoutEngine.apply(op, to: layout, in: current) }
        updated.layout = layout
        if byAgent {
            try BrowserTabs.refuseClosingHeld(by: ops, from: current, layout: layout)
            try BrowserTabs.refuseClosingNotes(by: ops, from: current, layout: layout)
            try SimulatorTabs.refuseClosingNotes(by: ops, from: current, layout: layout)
        }
        // Closing a browser tab's surface removes the tab itself, in this same write (#255).
        updated.browserTabs = BrowserTabs.removingClosed(by: ops, from: current, layout: layout)
        // Closing a simulator tab's surface removes its record in this same write (#290).
        updated.simulatorTabs = SimulatorTabs.removingClosed(by: ops, from: current, layout: layout)
        // Closing a preview tab's surface removes its record in this same write (#475).
        updated.previewTabs = PreviewTabs.removingClosed(by: ops, from: current, layout: layout)
        // Closing a panel tab's surface removes its record in this same write (#1416).
        updated.panelTabs = PanelTabs.removingClosed(by: ops, from: current, layout: layout)
        guard updated != current else { return current }
        try persist(updated, from: current)
        publishUpsert(updated, cause: "applyLayout")
        return updated
    }

    @discardableResult
    public func applyLayout(_ op: LayoutOp, to id: SessionID) throws -> Session {
        try applyLayout([op], to: id)
    }

    /// `layout.reveal` (#67): the tab must be open in the session's layout (`notFound`); a collapsed bottom/side region
    /// holding it is un-collapsed as an ordinary layout change (saved, `session.upserted`); then the one-shot
    /// `layout.revealed` goes to every connection, in this same actor turn. Unknown session `notFound`; archived
    /// `invalidRequest`. A `selection` (#1174) needs a preview tab and a valid range (`invalidRequest`) and rides the
    /// event. Returns the session after the change.
    @discardableResult
    public func revealTab(_ surface: Surface, in id: SessionID, selection: EditorLineRange? = nil) throws -> Session {
        guard let current = sessionsByID[id] else { throw ProtocolError(code: .notFound, message: "No such session \(id)") }
        guard current.status != .archived else { throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived") }
        if let selection {
            guard case .preview = surface else {
                throw ProtocolError(code: .invalidRequest, message: "Only a file preview tab takes a selection")
            }
            guard selection.isValid else { throw ProtocolError(code: .invalidRequest, message: "That line range isn't valid") }
        }
        let layout = current.effectiveLayout
        guard let region = layout.region(of: surface) else {
            throw ProtocolError(code: .notFound, message: "\(surface.id) isn't open in \(current.name)")
        }
        let revealed = layout.isCollapsed(region) ? try applyLayout([.setCollapsed(region, false)], to: id) : current
        publish(.layoutRevealed(LayoutRevealParams(sessionID: id, surface: surface, selection: selection)))
        return revealed
    }

    /// `browser.open` (#255): adds the tab (or reuses the session's tab already on `url`), places and shows it, then
    /// persists and publishes the session once. Unknown session `notFound`; archived `invalidRequest`.
    public func openBrowserTab(
        url: String, region: LayoutRegion?, in id: SessionID, newID: BrowserTabID, reusing: Bool = true,
        after opener: BrowserTabID? = nil, openedBy agent: AgentID? = nil
    ) throws -> BrowserTabID {
        guard let current = sessionsByID[id] else { throw ProtocolError(code: .notFound, message: "No such session \(id)") }
        guard current.status != .archived else { throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived") }
        let (updated, tab) = try BrowserTabs.open(url: url, region: region, in: current, newID: newID, reusing: reusing, after: opener, openedBy: agent)
        if updated != current {
            try persist(updated, from: current)
            publishUpsert(updated, cause: "openBrowserTab")
        }
        return tab
    }

    /// The browser host's committed URL and title (`BrowserService`) on the session holding the tab; nothing is
    /// published when nothing changed. Unknown tab `notFound`; archived session `invalidRequest`.
    @discardableResult
    func updateBrowserTab(_ params: BrowserTabs.Update) throws -> Session {
        guard let current = session(containingBrowserTab: params.tabID) else {
            throw ProtocolError(code: .notFound, message: "No such browser tab \(params.tabID)")
        }
        guard current.status != .archived else { throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived") }
        let updated = try BrowserTabs.update(params, in: current)
        guard updated != current else { return current }
        try persist(updated, from: current)
        publishUpsert(updated, cause: "updateBrowserTab")
        return updated
    }

    /// `browser.setAppearance` (v79): stores the tab's light/dark override (nil clears) with one save and one
    /// `session.upserted`; the same value publishes nothing. Unknown tab `notFound`; archived session `invalidRequest`.
    @discardableResult
    public func setBrowserAppearance(_ params: BrowserSetAppearanceParams) throws -> Session {
        guard let current = session(containingBrowserTab: params.tabID) else {
            throw ProtocolError(code: .notFound, message: "No such browser tab \(params.tabID)")
        }
        guard current.status != .archived else { throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived") }
        let updated = try BrowserTabs.setAppearance(params.appearance, of: params.tabID, in: current)
        guard updated != current else { return current }
        try persist(updated, from: current)
        publishUpsert(updated, cause: "setBrowserAppearance")
        return updated
    }

    /// The browser host's favicon report for a tab (#398, `BrowserTabs.setFavicon`): one save and one `session.upserted`
    /// when it changed. Unknown tab `notFound`; archived session or invalid PNG `invalidRequest`.
    @discardableResult
    func setBrowserFavicon(_ favicon: Data?, pageURL: String, of tabID: BrowserTabID) throws -> Session {
        guard let current = session(containingBrowserTab: tabID) else {
            throw ProtocolError(code: .notFound, message: "No such browser tab \(tabID)")
        }
        guard current.status != .archived else { throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived") }
        let updated = try BrowserTabs.setFavicon(favicon, pageURL: pageURL, of: tabID, in: current)
        guard updated != current else { return current }
        try persist(updated, from: current)
        publishUpsert(updated, cause: "setBrowserFavicon")
        return updated
    }

    /// Sets a browser tab's live fields in memory (#319) and publishes `browser.tabState` when they changed (returning
    /// it). Never writes a file. Unknown tab, no change, or anything but a clear on an archived session: nil.
    @discardableResult
    func setBrowserLive(_ id: BrowserTabID, _ mutate: @Sendable (inout BrowserLiveState) -> Void) -> BrowserTabState? {
        guard var session = session(containingBrowserTab: id), var tabs = session.browserTabs,
              let index = tabs.firstIndex(where: { $0.id == id }) else { return nil }
        var live = tabs[index].live
        mutate(&live)
        guard live != tabs[index].live else { return nil }
        if session.status == .archived, live != .none { return nil }
        tabs[index].live = live
        session.browserTabs = tabs
        sessionsByID[session.id] = session
        let state = BrowserTabState(sessionID: session.id, tab: tabs[index])
        publish(.browserTabState(state))
        return state
    }

    /// Every tab of the session back to no live state (#319: its host tabs are gone), one `browser.tabState` per tab
    /// that had some.
    func clearBrowserLive(in id: SessionID) {
        for tab in sessionsByID[id]?.browserTabs ?? [] where tab.live != .none {
            setBrowserLive(tab.id) { $0 = .none }
        }
    }

    /// `simulator.openTab` (#290): adds the tab (or reuses the session's tab already on `udid`), places and shows it, then
    /// persists and publishes the session once. Unknown session `notFound`; archived `invalidRequest`.
    /// `openedBy`: the agent whose tool asked (#1648).
    public func openSimulatorTab(
        udid: String?, region: LayoutRegion?, in id: SessionID, newID: SimulatorTabID, openedBy agent: AgentID? = nil
    ) throws -> SimulatorTabID {
        guard let current = sessionsByID[id] else { throw ProtocolError(code: .notFound, message: "No such session \(id)") }
        guard current.status != .archived else { throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived") }
        let (updated, tab) = try SimulatorTabs.open(udid: udid, region: region, in: current, newID: newID, openedBy: agent)
        if updated != current {
            try persist(updated, from: current)
            publishUpsert(updated, cause: "openSimulatorTab")
        }
        return tab
    }

    /// `preview.open` (#475): adds the tab (or reuses the session's tab already on `path`, the stored form the read scope
    /// answered), places and shows it, then persists and publishes the session once. Unknown session `notFound`; archived
    /// `invalidRequest`.
    public func openPreviewTab(path: String, region: LayoutRegion?, in id: SessionID, newID: PreviewTabID) throws -> PreviewTab {
        guard let current = sessionsByID[id] else { throw ProtocolError(code: .notFound, message: "No such session \(id)") }
        guard current.status != .archived else { throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived") }
        let (updated, tab) = try PreviewTabs.open(path: path, region: region, in: current, newID: newID)
        if updated != current {
            try persist(updated, from: current)
            publishUpsert(updated, cause: "openPreviewTab")
        }
        return tab
    }

    /// `panel.open` (#1416): adds the tab (or reuses the session's tab already on that panel with the same props), places
    /// and shows it, then persists and publishes the session once. Unknown session `notFound`; archived `invalidRequest`.
    public func openPanelTab(
        panel: String, props: [String: JSONValue]?, region: LayoutRegion?, in id: SessionID, newID: PanelTabID
    ) throws -> PanelTab {
        guard let current = sessionsByID[id] else { throw ProtocolError(code: .notFound, message: "No such session \(id)") }
        guard current.status != .archived else { throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived") }
        let (updated, tab) = try PanelTabs.open(panel: panel, props: props, region: region, in: current, newID: newID)
        if updated != current {
            try persist(updated, from: current)
            publishUpsert(updated, cause: "openPanelTab")
        }
        return tab
    }

    /// `panel.setState` (#1416): stores a panel tab's toolbar values; nothing is published when nothing changed. Unknown
    /// session or tab `notFound`; archived session `invalidRequest`.
    @discardableResult
    public func setPanelState(_ params: PanelSetStateParams) throws -> PanelTab {
        guard let current = sessionsByID[params.sessionID] else {
            throw ProtocolError(code: .notFound, message: "No such session \(params.sessionID)")
        }
        guard current.status != .archived else { throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived") }
        let (updated, tab) = try PanelTabs.setState(params.state, of: params.tabID, in: current)
        if updated != current {
            try persist(updated, from: current)
            publishUpsert(updated, cause: "setPanelState")
        }
        return tab
    }

    /// A panel run's facets of tab `id` (#1419): the manifest's title and symbol, and (when `setsBadge`) the tree's badge.
    /// Published only when something changed. Unknown session or tab `notFound`; archived session `invalidRequest`.
    public func setPanelFacets(
        of id: PanelTabID, in sessionID: SessionID, title: String?, symbol: String?, badge: PanelBadge?, setsBadge: Bool
    ) throws {
        guard let current = sessionsByID[sessionID] else { throw ProtocolError(code: .notFound, message: "No such session \(sessionID)") }
        guard current.status != .archived else { throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived") }
        let updated = try PanelTabs.setFacets(of: id, in: current, title: title, symbol: symbol, badge: badge, setsBadge: setsBadge)
        guard updated != current else { return }
        try persist(updated, from: current)
        publishUpsert(updated, cause: "setPanelFacets")
    }

    /// The session's panel tab `tab`; `notFound` for an unknown session or tab.
    public func panelTab(_ tab: PanelTabID, in id: SessionID) throws -> PanelTab {
        guard let session = sessionsByID[id] else { throw ProtocolError(code: .notFound, message: "No such session \(id)") }
        guard let found = session.panelTabs?.first(where: { $0.id == tab }) else {
            throw ProtocolError(code: .notFound, message: "No such panel \(tab) in \(session.name)")
        }
        return found
    }

    /// `simulator.setTabDevice` (#290): stores the device a tab shows; nothing is published when nothing changed. Unknown
    /// session or tab `notFound`; archived session `invalidRequest`.
    @discardableResult
    public func setSimulatorTabDevice(_ params: SimulatorTabDeviceParams) throws -> Session {
        guard let current = sessionsByID[params.sessionID] else {
            throw ProtocolError(code: .notFound, message: "No such session \(params.sessionID)")
        }
        guard current.status != .archived else { throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived") }
        let updated = try SimulatorTabs.setDevice(params, in: current)
        guard updated != current else { return current }
        try persist(updated, from: current)
        publishUpsert(updated, cause: "setSimulatorTabDevice")
        return updated
    }

    /// Replaces the account list and the host-wide defaults mirrored for clients (`AccountStore` owns them), publishing
    /// `accounts.default` (naming the provider) for each default that changed (providers in id order) and `accounts` when
    /// the list did, in that order, so removing the
    /// default account never leaves clients with a list that lacks the account their global still names.
    /// `revision` is `AccountStore.listing()`'s: a listing older than the last one applied is dropped, since publishers
    /// read it on the store's actor and apply it here, and two of them can arrive out of order.
    public func setAccounts(_ accounts: [Account], defaultAccountIDs: [ProviderID: AccountID], revision: UInt64) async {
        guard revision >= accountsRevision else { return }
        accountsRevision = revision
        let before = self.defaultAccountIDs
        if defaultAccountIDs != before {
            self.defaultAccountIDs = defaultAccountIDs
            for provider in Set(before.keys).union(defaultAccountIDs.keys).sorted() where before[provider] != defaultAccountIDs[provider] {
                // Claude's event keeps its original shape (no provider), another provider's names it.
                let named: ProviderID? = provider == .claude ? nil : provider
                publish(.accountsDefault(DefaultAccount(accountID: defaultAccountIDs[provider], provider: named)))
            }
        }
        storedAccounts = accounts
        publishAccounts()
    }

    /// Replaces the read-only System accounts (the person's own login per provider), listed before the registered ones.
    /// Publishes `accounts` when the merged list changed.
    public func setSystemAccounts(_ accounts: [Account]) {
        systemAccounts = accounts
        publishAccounts()
    }

    /// A turn found System account `id` signed out: flags it for a new sign-in (keeps who it was) and publishes. Nothing
    /// for an id not listed or already flagged.
    func flagSystemNeedsReauth(_ id: AccountID) {
        guard let index = systemAccounts.firstIndex(where: { $0.id == id }), !systemAccounts[index].needsReauth else { return }
        systemAccounts[index].needsReauth = true
        publishAccounts()
    }

    /// Seeds the System accounts at startup without an event: they are in the first Welcome.
    func restoreSystemAccounts(_ accounts: [Account]) {
        systemAccounts = accounts
        self.accounts = systemAccounts + storedAccounts
    }

    private func publishAccounts() {
        let merged = systemAccounts + storedAccounts
        guard merged != accounts else { return }
        accounts = merged
        publish(.accountsUpdated(merged))
    }

    /// Seeds the host cache's mirror at startup, without events (`HostCacheStore.load`).
    /// Every provider's catalog and commands; an empty list is no entry.
    func restoreHostCache(
        usage: [AccountID: AccountUsage], modelCatalogs: [ProviderID: [ModelInfo]], slashCommands: [ProviderID: [String]],
        slashCommandUsage: [ProviderID: [String: SlashCommandUse]] = [:]
    ) {
        self.usage = usage
        self.modelCatalogs = modelCatalogs.filter { !$0.value.isEmpty }
        self.slashCommands = slashCommands.filter { !$0.value.isEmpty }
        self.slashCommandUsage = slashCommandUsage.filter { !$0.value.isEmpty }
    }

    /// Replaces `provider`'s slash command usage and publishes it (`slashCommandUsage {provider, usage}`); every recorded
    /// run changes it. An empty map removes the entry.
    func setSlashCommandUsage(provider: ProviderID, _ usage: [String: SlashCommandUse]) {
        slashCommandUsage[provider] = usage.isEmpty ? nil : usage
        publish(.slashCommandUsageUpdated(provider: provider, usage: usage))
    }

    /// Sets one account's usage and publishes the whole map (`HostCacheStore` owns and persists it).
    func setUsage(account: AccountID, _ value: AccountUsage) {
        usage[account] = value
        publish(.usageUpdated(usage))
    }

    /// Drops a removed account's usage and publishes the map, unless it had none.
    func removeUsage(account: AccountID) {
        guard usage.removeValue(forKey: account) != nil else { return }
        publish(.usageUpdated(usage))
    }

    /// Replaces `provider`'s model catalog and publishes it (`modelCatalog {provider, models}`), only when it changed;
    /// other providers' are untouched. An empty list removes the entry.
    func setModelCatalog(provider: ProviderID, _ models: [ModelInfo]) {
        guard models != modelCatalogs[provider] ?? [] else { return }
        modelCatalogs[provider] = models.isEmpty ? nil : models
        publish(.modelCatalogUpdated(provider: provider, models: models))
    }

    /// Seeds the provider list at startup, before any client connects, without an event (as `restoreHostCache` does).
    func restoreProviders(_ infos: [ProviderInfo]) {
        providers = infos
    }

    /// Seeds Full Disk Access at startup without an event.
    func restoreFullDiskAccess(_ value: Bool) {
        fullDiskAccess = value
    }

    /// Records Full Disk Access and publishes `host.access`, only when it changed.
    func setFullDiskAccess(_ value: Bool) {
        guard value != fullDiskAccess else { return }
        fullDiskAccess = value
        publish(.hostAccessUpdated(HostAccess(fullDiskAccess: value)))
    }

    /// Records the VM images and publishes `vmImage.updated`, only when they changed (#1045).
    func setVMImage(_ value: VMImageState) {
        guard value != vmImage else { return }
        vmImage = value
        publish(.vmImageUpdated(value))
    }

    /// Seeds the host's settings at startup without an event.
    func restoreHostSettings(_ value: HostSettings) {
        hostSettings = withUnavailableModels(value)
    }

    /// Records the host's settings and publishes `host.settings`, only when they changed. `unavailableModels` is the
    /// store's own (`recordUnavailableModel`), whatever `value` says.
    func setHostSettings(_ value: HostSettings) {
        let value = withUnavailableModels(value)
        guard value != hostSettings else { return }
        hostSettings = value
        publish(.hostSettingsUpdated(value))
    }

    /// Per provider, the models refused as not found since start (#814), oldest first; memory only.
    private(set) var unavailableModels: [ProviderID: [String]] = [:]
    /// At most this many per provider: a new one past it drops the oldest.
    static let maxUnavailableModels = 16

    /// Lists `model` as refused for `provider` (republishing the host settings), once.
    func recordUnavailableModel(_ model: String, provider: ProviderID) {
        var list = unavailableModels[provider] ?? []
        guard !list.contains(model) else { return }
        list.append(model)
        unavailableModels[provider] = Array(list.suffix(Self.maxUnavailableModels))
        republishUnavailableModels()
    }

    /// `model` ran a turn for `provider`: it is no longer listed as refused.
    func clearUnavailableModel(_ model: String, provider: ProviderID) {
        guard var list = unavailableModels[provider], list.contains(model) else { return }
        list.removeAll { $0 == model }
        unavailableModels[provider] = list.isEmpty ? nil : list
        republishUnavailableModels()
    }

    private func withUnavailableModels(_ value: HostSettings) -> HostSettings {
        var value = value
        value.unavailableModels = unavailableModels.isEmpty ? nil : unavailableModels
        return value
    }

    /// The settings as published, with the current list; nothing before the host settings are first resolved.
    private func republishUnavailableModels() {
        guard let hostSettings else { return }
        setHostSettings(hostSettings)
    }

    /// Records the drain (nil: none) and publishes `daemon.drain`, only when it changed.
    func setDrain(_ value: DaemonDrain?) {
        guard value != drain else { return }
        drain = value
        publish(.daemonDrain(DaemonDrainEvent(drain: value)))
    }

    /// Replaces the provider list and publishes it (`providers`), only when it changed.
    func setProviders(_ infos: [ProviderInfo]) {
        guard infos != providers else { return }
        providers = infos
        publish(.providersUpdated(infos))
    }

    /// Replaces `provider`'s host slash commands and publishes them (`slashCommands {provider, names}`), only when they
    /// changed; other providers' are untouched. An empty list removes the entry.
    func setSlashCommands(provider: ProviderID, _ names: [String]) {
        guard names != slashCommands[provider] ?? [] else { return }
        slashCommands[provider] = names.isEmpty ? nil : names
        publish(.slashCommandsUpdated(provider: provider, names: names, details: slashCommandDetails[provider] ?? []))
    }

    /// Merges `provider`'s slash command descriptions and hints by name: incoming (sanitized) replace stored ones of the
    /// same name, the rest stay after them; a name reported without text drops its stored text and isn't kept. Capped at
    /// `SlashCommandList.maxCount` (newest first) and `HostCacheStore.maxProviders`; publishes `slashCommands` (with the
    /// host's names) only when the list changed. Host-level, not persisted.
    func mergeSlashCommandDetails(provider: ProviderID, _ details: [SlashCommandDetail]) {
        let incoming = SlashCommandDetail.sanitized(details)
        guard !incoming.isEmpty else { return }
        let stored = slashCommandDetails[provider] ?? []
        guard !stored.isEmpty || slashCommandDetails.count < HostCacheStore.maxProviders else { return }
        let names = Set(incoming.map(\.name))
        let kept = stored.filter { !names.contains($0.name) }
        let merged = SlashCommandDetail.sanitized(incoming.filter { $0.description != nil || $0.argumentHint != nil } + kept)
        // Content only: the same details in another order (probe vs agent launch) change nothing and publish nothing.
        guard Dictionary(uniqueKeysWithValues: merged.map { ($0.name, $0) })
            != Dictionary(uniqueKeysWithValues: stored.map { ($0.name, $0) }) else { return }
        slashCommandDetails[provider] = merged.isEmpty ? nil : merged
        publish(.slashCommandsUpdated(provider: provider, names: slashCommands[provider] ?? [], details: merged))
    }

    /// Publishes the paired-device list (`DeviceStore` owns it; it is not in snapshots, clients ask with `device.list`).
    /// `revision` is `DeviceStore.listing()`'s: a list older than the last one published is dropped, since two publishers
    /// can arrive here out of order.
    func setDevices(_ devices: [Device], revision: Int) {
        guard revision > devicesRevision else { return }
        devicesRevision = revision
        publish(.devicesUpdated(devices))
    }

    /// Publishes an event that carries no state (`account.loginNeedsCode`, `account.loginResult`). Nothing in a snapshot
    /// changes, so it needs none of a state event's watermark care, but publishing it here keeps `StateStore` the only
    /// `EventHub` publisher.
    /// `only`: the one connection it goes to (#1707).
    public func publishNotice(_ event: Event, only connection: UUID? = nil) {
        publish(event, only: connection)
    }

    /// Snapshot plus the seq of the last event it reflects (and the epoch that seq belongs to), read in one actor turn.
    public func welcomeState() -> (snapshot: Snapshot, seq: UInt64, epoch: String) {
        (snapshot, hub.lastSeq, hub.epoch)
    }

    /// Publishes `session.upserted`, coalesced per session (#630): an upsert goes out at once unless the session's
    /// window is open (`upsertWindow` after its previous one) and it changes only quiet fields (`edge(of:)`): then it is
    /// held, the newest replacing an older one, until the window ends (which opens the next) or any other event goes out
    /// (`publish`). Marked with its cause in the perf trace (#626): the `StateStore` method, or for `updateSession` its
    /// caller; a held upsert as `held` when it goes out.
    private func publishUpsert(_ session: Session, cause: @autoclosure () -> String) {
        guard upsertWindow > .zero else { return emitUpsert(session, cause: cause()) }
        let edge = Self.edge(of: session)
        if let window = upsertWindows[session.id] {
            guard window.edge != edge else {
                upsertWindows[session.id]?.held = session
                return
            }
        } else {
            startUpsertWindow(session.id)
        }
        upsertWindows[session.id] = UpsertWindow(edge: edge, held: nil)
        emitUpsert(session, cause: cause())
    }

    private func emitUpsert(_ session: Session, cause: @autoclosure () -> String) {
        if Perf.daemon.isEnabled {
            let cause = cause()
            Perf.daemon.emitEvent(Perf.Name.sessionUpserted, "\(cause, privacy: .public)")
        }
        hub.publish(.sessionUpserted(session))
    }

    /// Every `project.upserted` goes out here, logged with what changed since `old` (#1257).
    private func publishProject(_ project: Project, was old: Project?) {
        ProjectUpsertLog.log(from: old, to: project)
        publish(.projectUpserted(project))
    }

    /// Every event but `session.upserted` goes out here: the held upserts of the sessions it is about first, so it never
    /// overtakes their state. Host-wide events and another session's leave a held upsert waiting for its window.
    private func publish(_ event: Event, only connection: UUID? = nil) {
        if upsertWindows.values.contains(where: { $0.held != nil }) {
            for id in Self.sessions(concernedBy: event, in: upsertWindows) { flushHeldUpsert(id) }
        }
        hub.publish(event, only: connection)
    }

    /// The sessions an event is about (the `upsertWindows` ones of a removed project).
    private static func sessions(concernedBy event: Event, in windows: [SessionID: UpsertWindow]) -> [SessionID] {
        switch event {
        case .agentContext(let update): [update.sessionID]
        case .sessionRemoved(let removed): [removed.sessionID]
        case .browserTabState(let state): [state.sessionID]
        case .browserNotes(let notes): [notes.sessionID]
        case .browserAgentPointer(let event): [event.sessionID]
        case .browserSectionAction(let action): [action.sessionID]
        case .simulatorNotes(let notes): [notes.sessionID]
        case .panelView(let view): [view.sessionID]
        case .layoutRevealed(let reveal): [reveal.sessionID]
        case .projectRemoved(let removed): windows.filter { $0.value.edge.projectID == removed.projectID }.map(\.key)
        default: []
        }
    }

    private func flushHeldUpsert(_ id: SessionID) {
        guard let held = upsertWindows[id]?.held else { return }
        upsertWindows[id] = UpsertWindow(edge: Self.edge(of: held), held: nil)
        emitUpsert(held, cause: "held")
    }

    private func startUpsertWindow(_ id: SessionID) {
        let (clock, window) = (clock, upsertWindow)
        Task { [weak self] in
            try? await clock.sleep(for: window)
            await self?.endUpsertWindow(id)
        }
    }

    /// Publishes what the window held and opens the next; a window that held nothing closes.
    private func endUpsertWindow(_ id: SessionID) {
        defer { upsertWindowEnds += 1 }
        guard let window = upsertWindows[id] else { return }
        guard let held = window.held else {
            upsertWindows[id] = nil
            return
        }
        upsertWindows[id] = UpsertWindow(edge: Self.edge(of: held), held: nil)
        emitUpsert(held, cause: "held")
        startUpsertWindow(id)
    }

    /// The session without its quiet fields. A change to anything left (status, unread, agents but their context,
    /// layout, name, account, workspace…) is what notifications, services and a person's clicks wait on: never held.
    /// Quiet: activity time, git, terminals, browser/simulator/preview/panel tabs (opening or closing one changes the layout),
    /// the retitle countdown, context usage (`agent.context`), when an agent was last prompted or active.
    static func edge(of session: Session) -> Session {
        var edge = session
        edge.lastActivityAt = .distantPast
        edge.git = nil
        edge.terminals = []
        edge.browserTabs = nil
        edge.simulatorTabs = nil
        edge.previewTabs = nil
        edge.panelTabs = nil
        edge.retitle = nil
        for index in edge.agents.indices {
            edge.agents[index].context = nil
            edge.agents[index].promptedAt = nil
            edge.agents[index].activeAt = nil
        }
        return edge
    }

    /// One write transaction on the daemon database, on the actor; a no-op when memory only.
    private func write(_ body: (DaemonTransaction) throws -> Void) throws {
        guard let database else { return }
        let signpost = Perf.daemon.beginInterval(Perf.Name.stateWrite, id: Perf.daemon.makeSignpostID())
        defer { Perf.daemon.endInterval(Perf.Name.stateWrite, signpost) }
        try database.write(body)
    }

    private static func encode(_ value: some Encodable, userInfo: [CodingUserInfoKey: any Sendable] = [:]) throws -> Data {
        let encoder = PercolatorJSON.encoder()
        encoder.userInfo.merge(userInfo) { _, new in new }
        return try encoder.encode(value)
    }
}
