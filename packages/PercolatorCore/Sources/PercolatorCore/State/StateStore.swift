import Foundation
import os
import PercolatorProtocol

/// Something `StateStore.load()` skipped or set aside.
public struct StateIssue: Sendable, Equatable {
    public var file: String
    public var message: String
}

public enum StateError: Error, Equatable, Sendable {
    case unknownProject(ProjectID)
    case unknownSession(SessionID)
}

/// Daemon-owned metadata for projects and sessions, persisted per project as versioned JSON.
/// Project files, the sidebar, and a session's creation, deletion and status changes hit disk before memory, so their
/// failed write never leaves memory ahead of disk. Every other session change is write-behind (#646): memory and the
/// publish at once, the project's sessions file at most `saveDelay` later off the actor (`SessionsFileWriter`); a crash
/// loses at most that window, `flush` (daemon stop) loses nothing.
public actor StateStore {
    /// Bump only for changes older daemons can't read; additive fields must decode with defaults.
    public static let schemaVersion = 1

    private struct ProjectFile: Codable {
        var version: Int
        var project: Project
    }

    private struct SessionsFile: Codable {
        var version: Int
        var sessions: [Session]
    }

    private struct SidebarFile: Codable {
        var version: Int
        var layout: SidebarLayout
    }

    private struct VersionProbe: Decodable {
        var version: Int
    }

    static let logger = Logger(subsystem: "dev.percolator.daemon", category: "state")

    /// The store's executor (#649): project, sidebar and lifecycle writes are synchronous on the actor (a failed write
    /// must throw before memory changes, with no suspension for another call to slip in), so the actor runs on a queue of
    /// its own, never a cooperative-pool thread (`BlockingIO`).
    static let queueLabel = "dev.percolator.daemon.state"
    private let queue = DispatchSerialQueue(label: queueLabel, qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let paths: PercolatorPaths
    private let hub: EventHub
    private var projectsByID: [ProjectID: Project] = [:]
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
    /// The UI-test VM images (`VMImageSetup`); nil until it learns something. Never persisted.
    public private(set) var vmImage: VMImageState?
    /// The host's settings (`HostSettingsService`); nil when this daemon runs none (tests).
    public private(set) var hostSettings: HostSettings?
    /// The restart/quit waiting for idle agents (`DaemonDrainer`, #494); live, never persisted.
    public private(set) var drain: DaemonDrain?
    /// The `DeviceStore` revision last published (`setDevices`).
    private var devicesRevision = 0
    /// The stored sidebar layout (`sidebar.json`, #304): manual order and sort modes, normalised but never sorted.
    /// Clients and `projects` see `sidebar` (the effective layout).
    private var sidebarLayout = SidebarLayout.empty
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

    /// How long a write-behind session change may stay unwritten (#646): the first change of a clean project schedules
    /// one write that much later, carrying every change made by then (a throttle, not a resetting debounce, so steady
    /// changes still land): at most one deferred write per project per `saveDelay`.
    public static let defaultSaveDelay: Duration = .seconds(2)
    private let saveDelay: Duration
    private let writer = SessionsFileWriter()
    /// Handed to each sessions-file write, in order (`SessionsFileWriter` drops a write older than one written).
    private var writeSeq: UInt64 = 0
    /// Projects whose sessions file lacks a change memory holds, each with its deferred write's timer (cancelled when an
    /// immediate write or `flush` takes the changes first).
    private var dirtyProjects: [ProjectID: Task<Void, Never>] = [:]
    /// Deferred writes failed in a row per project: each doubles the retry delay, up to `maxRetryDoublings`.
    private var failureStreaks: [ProjectID: Int] = [:]
    private static let maxRetryDoublings = 5
    /// Set by `close` (daemon stop): no deferred write is scheduled or retried, as another daemon may own the home next.
    private var closed = false
    /// Deferred writes written, deferred checks run, deferred writes failed (tests wait on them).
    private(set) var deferredSaves = 0
    private(set) var deferredSaveChecks = 0
    private(set) var deferredSaveFailures = 0

    public init(
        paths: PercolatorPaths, hub: EventHub, clock: any Clock<Duration> = ContinuousClock(),
        upsertWindow: Duration = StateStore.defaultUpsertWindow, saveDelay: Duration = StateStore.defaultSaveDelay
    ) {
        self.paths = paths
        self.hub = hub
        self.clock = clock
        self.upsertWindow = upsertWindow
        self.saveDelay = saveDelay
    }

    /// Writes every project with an unwritten session change now and returns once all writes queued so far are done
    /// (start of daemon stop, tests). A failed write is retried like a deferred one.
    public func flush() async {
        for project in dirtyProjects.keys { saveDeferred(project) }
        await writer.drain()
    }

    /// `flush`, then never schedule or retry a deferred write again (end of daemon stop, before its lock goes): a later
    /// change stays in memory only.
    public func close() async {
        closed = true
        await flush()
    }

    /// Projects with a deferred write scheduled (tests: each is one sleeper on `clock`).
    var pendingSaves: Int { dirtyProjects.count }

    /// Returns once every deferred write handed to the writer so far is done (tests).
    func settleWrites() async {
        await writer.drain()
    }

    /// Loads every readable project. Unreadable files are quarantined and files from a newer schema are
    /// skipped; neither stops the rest from loading.
    @discardableResult
    public func load() throws -> [StateIssue] {
        let fileManager = FileManager.default
        var issues: [StateIssue] = []
        sweepRemovedProjects()
        // Before the projects guard below: a home with a layout file but no projects directory keeps its layout.
        if fileManager.fileExists(atPath: paths.sidebarFile.path),
           case let .loaded(file) = read(paths.sidebarFile, as: SidebarFile.self, issues: &issues) {
            sidebarLayout = file.layout
        }
        guard fileManager.fileExists(atPath: paths.projectsRoot.path) else {
            logIssues(issues)
            finishSidebarLoad()
            return issues
        }
        for directory in try fileManager.contentsOfDirectory(at: paths.projectsRoot, includingPropertiesForKeys: nil) {
            let projectURL = directory.appending(path: "project.json")
            guard fileManager.fileExists(atPath: projectURL.path),
                  case let .loaded(projectFile) = read(projectURL, as: ProjectFile.self, issues: &issues) else { continue }
            // A project.json that couldn't be moved aside is not .loaded, so it never reaches here.
            var project = projectFile.project
            // A hand-edited list goes out to clients: hold it to what a launch's report would store (#197).
            project.slashCommands = project.slashCommands.flatMap(Self.sanitizedSlashCommands)
            // Derived: a hand-edited file can't set it (ProjectSettingsService computes it after load).
            project.settings = nil
            guard PercolatorPaths.isSafeFileName(project.id.local) else {
                // Its ID would name directories under the root; a hand-edited one could point anywhere.
                issues.append(StateIssue(file: projectURL.path, message: "Skipped: project id \(project.id) is not a safe file name"))
                continue
            }
            var sessions: [Session] = []
            let sessionsURL = directory.appending(path: "sessions.json")
            if fileManager.fileExists(atPath: sessionsURL.path) {
                switch read(sessionsURL, as: SessionsFile.self, issues: &issues) {
                case .loaded(let file):
                    sessions = file.sessions
                case .newer:
                    // Loading the project would let its next session save overwrite the newer file.
                    issues.append(StateIssue(file: projectURL.path, message: "Skipped: its sessions were written by a newer percolatord"))
                    continue
                case .unreadable(quarantined: true):
                    break
                case .unreadable(quarantined: false):
                    // The corrupt file is still in place; the next session save would overwrite it.
                    issues.append(StateIssue(file: projectURL.path, message: "Skipped: its sessions file is corrupt and could not be moved aside"))
                    continue
                }
            }
            projectsByID[project.id] = project
            for session in sessions {
                guard session.projectID == project.id else {
                    issues.append(StateIssue(file: sessionsURL.path, message: "Session \(session.id) belongs to project \(session.projectID); skipped"))
                    continue
                }
                // #475: a preview tab the layout doesn't place, or a preview surface without its tab, is dropped.
                // #893 (ADR 0020): a retired Home tab (an older daemon's project home) is dropped.
                var loaded = PreviewTabs.loaded(session)
                loaded.layout = loaded.layout?.droppingRetiredHome()
                sessionsByID[session.id] = loaded
            }
        }
        logIssues(issues)
        finishSidebarLoad()
        return issues
    }

    /// Normalises the loaded layout once projects and sessions are known (never sorts) and records it as published.
    private func finishSidebarLoad() {
        sidebarLayout = normalizedSidebar()
        lastPublished = sidebar
    }

    /// Providers a project keeps a slash command list for; a hand-edited file's further ones are dropped on load.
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

    private enum ReadOutcome<T> {
        case loaded(T)
        /// Written by a newer schema; left untouched.
        case newer
        /// Corrupt; `quarantined` is false when it couldn't be moved aside and is still in place.
        case unreadable(quarantined: Bool)
    }

    private func read<T: Decodable>(_ url: URL, as type: T.Type, issues: inout [StateIssue]) -> ReadOutcome<T> {
        let decoder = PercolatorJSON.decoder()
        do {
            let data = try Data(contentsOf: url)
            if let probe = try? decoder.decode(VersionProbe.self, from: data), probe.version > Self.schemaVersion {
                issues.append(StateIssue(file: url.path, message: "Written by a newer percolatord (schema \(probe.version)); skipped"))
                return .newer
            }
            return .loaded(try decoder.decode(T.self, from: data))
        } catch {
            let stamp = "\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8).lowercased())"
            let quarantine = url.deletingLastPathComponent().appending(path: "\(url.lastPathComponent).corrupt-\(stamp)")
            let outcome: String
            let quarantined: Bool
            do {
                try FileManager.default.moveItem(at: url, to: quarantine)
                outcome = "moved to \(quarantine.lastPathComponent)"
                quarantined = true
            } catch {
                outcome = "could not move it aside (\(error.localizedDescription))"
                quarantined = false
            }
            issues.append(StateIssue(file: url.path, message: "Unreadable (\(error.localizedDescription)); \(outcome)"))
            return .unreadable(quarantined: quarantined)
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
            try write(SidebarFile(version: Self.schemaVersion, layout: layout), to: paths.sidebarFile)
            sidebarLayout = layout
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

    public func session(containingTerminal id: TerminalID) -> Session? {
        sessionsByID.values.first { $0.terminals.contains { $0.id == id } }
    }

    public func session(containingBrowserTab id: BrowserTabID) -> Session? {
        sessionsByID.values.first { $0.browserTabs?.contains { $0.id == id } == true }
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

    public func sessions(in projectID: ProjectID) -> [Session] {
        sessionsByID.values.filter { $0.projectID == projectID }.sorted(by: Self.createdFirst)
    }

    public var snapshot: Snapshot {
        Snapshot(
            projects: projects, sessions: sessionsByID.values.sorted(by: Self.createdFirst), accounts: accounts,
            usage: usage, providers: providers, modelCatalogs: modelCatalogs, sidebar: sidebar,
            defaultAccountID: defaultAccountID, defaultAccountIDs: defaultAccountIDs, slashCommands: slashCommands,
            fullDiskAccess: fullDiskAccess, slashCommandDetails: slashCommandDetails, hostSettings: hostSettings, drain: drain,
            slashCommandUsage: slashCommandUsage, lowSpaceVolumes: lowSpaceVolumes, vmImage: vmImage
        )
    }

    /// Replaces the low-space list and publishes it (`disk.lowSpaceState`) when it changed; an unchanged list sends nothing.
    func setLowSpaceVolumes(_ volumes: [DiskLowVolume]) {
        guard volumes != lowSpaceVolumes else { return }
        lowSpaceVolumes = volumes
        publish(.diskLowSpaceState(DiskLowSpaceState(volumes: volumes)))
    }

    private func save(_ project: Project) throws {
        // `settings` is derived (ProjectSettingsService recomputes it): never written to disk.
        var stored = project
        stored.settings = nil
        // Legacy tint/agentDefaults stay on disk until migration clears them (#248).
        try write(
            ProjectFile(version: Self.schemaVersion, project: stored), to: projectFile(project.id),
            userInfo: [.persistsLegacyProjectSettings: true]
        )
        projectsByID[project.id] = project
    }

    /// Writes the project's sessions file with `session` in it now, then stores it (creation, status changes).
    private func save(_ session: Session) throws {
        guard projectsByID[session.projectID] != nil else { throw StateError.unknownProject(session.projectID) }
        let siblings = sessionsByID.values.filter { $0.projectID == session.projectID && $0.id != session.id }
        try writeSessions(siblings + [session], of: session.projectID)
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
        markDirty(updated.projectID)
    }

    /// Writes `sessions` as the project's whole sessions file now, on the actor; it holds every change memory had, so
    /// the project's pending deferred write has nothing left.
    private func writeSessions(_ sessions: [Session], of project: ProjectID) throws {
        writeSeq += 1
        try writer.writeNow(Self.sessionsFile(sessions), to: sessionsFile(project), of: project, seq: writeSeq)
        clearDirty(project)
    }

    private static func sessionsFile(_ sessions: [Session]) -> SessionsFile {
        // `git` (GitStatusService recomputes it) and browser tabs' live fields (#319) are derived: never written to disk.
        let stored = sessions.sorted(by: Self.createdFirst).map { stored in
            var stored = stored
            stored.git = nil
            stored.browserTabs = stored.browserTabs?.map(\.withoutLive)
            return stored
        }
        return SessionsFile(version: Self.schemaVersion, sessions: stored)
    }

    /// Schedules the project's deferred write `delay` from now (default `saveDelay`) unless one is pending or the store
    /// is closed.
    private func markDirty(_ project: ProjectID, after delay: Duration? = nil) {
        guard !closed, dirtyProjects[project] == nil else { return }
        let (clock, delay) = (clock, delay ?? saveDelay)
        dirtyProjects[project] = Task { [weak self] in
            do { try await clock.sleep(for: delay) } catch { return }
            await self?.runDeferredSave(project)
        }
    }

    /// Drops the project's pending deferred write and cancels its timer (true: one was pending).
    @discardableResult
    private func clearDirty(_ project: ProjectID) -> Bool {
        guard let timer = dirtyProjects.removeValue(forKey: project) else { return false }
        timer.cancel()
        return true
    }

    private func runDeferredSave(_ project: ProjectID) {
        defer { deferredSaveChecks += 1 }
        saveDeferred(project)
    }

    /// Hands the project's sessions to the writer if a change is still unwritten (an immediate write in between took it).
    /// The actor only snapshots; encoding and I/O run on the writer's queue.
    private func saveDeferred(_ project: ProjectID) {
        guard clearDirty(project), projectsByID[project] != nil else { return }
        writeSeq += 1
        writer.writeLater(Self.sessionsFile(sessions(in: project)), to: sessionsFile(project), of: project, seq: writeSeq) { [weak self] outcome in
            Task { await self?.deferredSaveEnded(project, outcome) }
        }
    }

    /// A failed write is tried again later, the delay doubling with each failure in a row (`saveDelay` x 2...32), unless
    /// the store is closed.
    private func deferredSaveEnded(_ project: ProjectID, _ outcome: SessionsFileWriter.Outcome) {
        switch outcome {
        case .written:
            deferredSaves += 1
            failureStreaks[project] = nil
        case .skipped: break
        case .failed:
            deferredSaveFailures += 1
            guard projectsByID[project] != nil else { return }
            let streak = min(failureStreaks[project, default: 0] + 1, Self.maxRetryDoublings)
            failureStreaks[project] = streak
            markDirty(project, after: saveDelay * (1 << streak))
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
        project.settings = settings
        projectsByID[id] = project
        publish(.projectUpserted(project))
        return true
    }

    /// Sets the project's live worktree pool counts (#750) in memory and publishes the project when they changed (true).
    /// Never writes a file (`Project.encode` leaves them out of `project.json`). Unknown project: false.
    @discardableResult
    public func setWorktreePool(_ id: ProjectID, _ counts: WorktreePoolCounts?) -> Bool {
        guard var project = projectsByID[id], project.worktreePool != counts else { return false }
        project.worktreePool = counts
        projectsByID[id] = project
        publish(.projectUpserted(project))
        return true
    }

    /// The project already registered at `path`, or the one `make` builds, saved and published.
    /// Check and insert happen in one actor turn, so concurrent adds of a path can't duplicate it.
    @discardableResult
    public func addProject(at path: String, make: @Sendable () -> Project) throws -> Project {
        if let existing = projectsByID.values.first(where: { $0.path == path }) {
            return existing
        }
        let project = make()
        try save(project)
        publish(.projectUpserted(project))
        publishSidebarIfChanged()
        return project
    }

    /// Applies `mutate` to the stored project, then persists and publishes it unless nothing changed.
    @discardableResult
    public func updateProject(_ id: ProjectID, _ mutate: @Sendable (inout Project) -> Void) throws -> Project {
        guard let current = projectsByID[id] else { throw StateError.unknownProject(id) }
        var updated = current
        mutate(&updated)
        // Only `setSettings` changes the derived settings, only `setWorktreePool` the live counts.
        updated.settings = current.settings
        updated.worktreePool = current.worktreePool
        guard updated != current else { return current }
        try save(updated)
        publish(.projectUpserted(updated))
        publishSidebarIfChanged()
        return updated
    }

    /// Forgets the project and every session of it (archived ones too) and deletes `projects/<id>/` (project and sessions
    /// files, terminal scrollback, turn, task and queue logs). The folder is first moved out of `projects/` (one rename:
    /// the commit point; a failure leaves the project loaded, on disk and removable again), then deleted (best effort: a
    /// leftover under `removed-projects/` is never loaded; `load` sweeps it). Publishes `project.removed`, then `sidebar`.
    public func removeProject(_ id: ProjectID) throws {
        guard projectsByID[id] != nil else { throw StateError.unknownProject(id) }
        // Before the move: a deferred write landing after it would recreate the folder. A failed move takes it back (the
        // project stays loaded and writable); pending changes die only with a removal that happened.
        writer.forget(id)
        let fileManager = FileManager.default
        let directory = paths.projectDirectory(id)
        if fileManager.fileExists(atPath: directory.path) {
            let trash = removedProjectsRoot
            let target = trash.appending(path: "\(id.local)-\(UUID().uuidString.prefix(8).lowercased())", directoryHint: .isDirectory)
            do {
                try fileManager.createDirectory(at: trash, withIntermediateDirectories: true)
                try fileManager.moveItem(at: directory, to: target)
            } catch {
                writer.remember(id)
                throw error
            }
            do {
                try fileManager.removeItem(at: target)
            } catch {
                Self.logger.error("Couldn't delete \(target.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        projectsByID[id] = nil
        sessionsByID = sessionsByID.filter { $0.value.projectID != id }
        clearDirty(id)
        failureStreaks[id] = nil
        // Pruned in memory whatever the write does: a stale id in the file is dropped again on load.
        let pruned = SidebarStore.pruning(id, from: sidebarLayout)
        if pruned != sidebarLayout {
            sidebarLayout = pruned
            do {
                try write(SidebarFile(version: Self.schemaVersion, layout: pruned), to: paths.sidebarFile)
            } catch {
                Self.logger.error("Couldn't save the sidebar layout: \(error.localizedDescription, privacy: .public)")
            }
        }
        publish(.projectRemoved(ProjectRemoved(projectID: id)))
        upsertWindows = upsertWindows.filter { $0.value.edge.projectID != id }
        publishSidebarIfChanged()
    }

    /// Where `removeProject` moves a project's folder before deleting it.
    private var removedProjectsRoot: URL { paths.root.appending(path: "removed-projects", directoryHint: .isDirectory) }

    /// Deletes what a removal left under `removed-projects/` (a crash or failure between its move and its delete). Best
    /// effort: a failure is logged and never stops the load.
    private func sweepRemovedProjects() {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: removedProjectsRoot.path) else { return }
        do {
            try fileManager.removeItem(at: removedProjectsRoot)
        } catch {
            Self.logger.error("Couldn't delete \(self.removedProjectsRoot.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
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
        let persisted = updated != current
        if persisted { try save(updated) }
        updated.settings = settings
        guard persisted || settings != current.settings else { return false }
        projectsByID[id] = updated
        publish(.projectUpserted(updated))
        if persisted { publishSidebarIfChanged() }
        return true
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
    /// cleanup of a failed write): a copy left in the file is still `.creating`, which the next start's `reconcile` drops.
    public func removeSession(_ id: SessionID) throws {
        guard let session = sessionsByID[id] else { throw StateError.unknownSession(id) }
        let siblings = sessionsByID.values.filter { $0.projectID == session.projectID && $0.id != id }
        do {
            try writeSessions(siblings, of: session.projectID)
        } catch {
            Self.logger.error("Couldn't save removing session \(id, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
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
        markDirty(session.projectID)
        publish(.agentContext(AgentContext(sessionID: id, agentID: agentID, context: next)))
        return session
    }

    /// Applies layout operations in order on top of the session's effective layout, then persists and publishes the
    /// session once. All or nothing: an op that fails leaves the stored layout untouched.
    @discardableResult
    public func applyLayout(_ ops: [LayoutOp], to id: SessionID) throws -> Session {
        guard let current = sessionsByID[id] else { throw StateError.unknownSession(id) }
        var updated = current
        var layout = current.effectiveLayout
        for op in ops { layout = try LayoutEngine.apply(op, to: layout, in: current) }
        updated.layout = layout
        // Closing a browser tab's surface removes the tab itself, in this same write (#255).
        updated.browserTabs = BrowserTabs.removingClosed(by: ops, from: current, layout: layout)
        // Closing a simulator tab's surface removes its record in this same write (#290).
        updated.simulatorTabs = SimulatorTabs.removingClosed(by: ops, from: current, layout: layout)
        // Closing a preview tab's surface removes its record in this same write (#475).
        updated.previewTabs = PreviewTabs.removingClosed(by: ops, from: current, layout: layout)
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
    /// `invalidRequest`. Returns the session after the change.
    @discardableResult
    public func revealTab(_ surface: Surface, in id: SessionID) throws -> Session {
        guard let current = sessionsByID[id] else { throw ProtocolError(code: .notFound, message: "No such session \(id)") }
        guard current.status != .archived else { throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived") }
        let layout = current.effectiveLayout
        guard let region = layout.region(of: surface) else {
            throw ProtocolError(code: .notFound, message: "\(surface.id) isn't open in \(current.name)")
        }
        let revealed = layout.isCollapsed(region) ? try applyLayout([.setCollapsed(region, false)], to: id) : current
        publish(.layoutRevealed(LayoutRevealParams(sessionID: id, surface: surface)))
        return revealed
    }

    /// `browser.open` (#255): adds the tab (or reuses the session's tab already on `url`), places and shows it, then
    /// persists and publishes the session once. Unknown session `notFound`; archived `invalidRequest`.
    public func openBrowserTab(
        url: String, region: LayoutRegion?, in id: SessionID, newID: BrowserTabID, reusing: Bool = true,
        after opener: BrowserTabID? = nil
    ) throws -> BrowserTabID {
        guard let current = sessionsByID[id] else { throw ProtocolError(code: .notFound, message: "No such session \(id)") }
        guard current.status != .archived else { throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived") }
        let (updated, tab) = try BrowserTabs.open(url: url, region: region, in: current, newID: newID, reusing: reusing, after: opener)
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
    public func openSimulatorTab(udid: String?, region: LayoutRegion?, in id: SessionID, newID: SimulatorTabID) throws -> SimulatorTabID {
        guard let current = sessionsByID[id] else { throw ProtocolError(code: .notFound, message: "No such session \(id)") }
        guard current.status != .archived else { throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived") }
        let (updated, tab) = try SimulatorTabs.open(udid: udid, region: region, in: current, newID: newID)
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
    public func publishNotice(_ event: Event) {
        publish(event)
    }

    /// Snapshot plus the seq of the last event it reflects (and the epoch that seq belongs to), read in one actor turn.
    public func welcomeState() -> (snapshot: Snapshot, seq: UInt64, epoch: String) {
        (snapshot, hub.lastSeq, hub.epoch)
    }

    private func projectFile(_ id: ProjectID) -> URL {
        paths.projectDirectory(id).appending(path: "project.json")
    }

    private func sessionsFile(_ id: ProjectID) -> URL {
        paths.projectDirectory(id).appending(path: "sessions.json")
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

    /// Every event but `session.upserted` goes out here: the held upserts of the sessions it is about first, so it never
    /// overtakes their state. Host-wide events and another session's leave a held upsert waiting for its window.
    private func publish(_ event: Event) {
        if upsertWindows.values.contains(where: { $0.held != nil }) {
            for id in Self.sessions(concernedBy: event, in: upsertWindows) { flushHeldUpsert(id) }
        }
        hub.publish(event)
    }

    /// The sessions an event is about (the `upsertWindows` ones of a removed project).
    private static func sessions(concernedBy event: Event, in windows: [SessionID: UpsertWindow]) -> [SessionID] {
        switch event {
        case .agentContext(let update): [update.sessionID]
        case .sessionRemoved(let removed): [removed.sessionID]
        case .browserTabState(let state): [state.sessionID]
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
    /// Quiet: activity time, git, terminals, browser/simulator/preview tabs (opening or closing one changes the layout),
    /// the retitle countdown, context usage (`agent.context`).
    static func edge(of session: Session) -> Session {
        var edge = session
        edge.lastActivityAt = .distantPast
        edge.git = nil
        edge.terminals = []
        edge.browserTabs = nil
        edge.simulatorTabs = nil
        edge.previewTabs = nil
        edge.retitle = nil
        for index in edge.agents.indices { edge.agents[index].context = nil }
        return edge
    }

    private func write(_ value: some Encodable, to url: URL, userInfo: [CodingUserInfoKey: any Sendable] = [:]) throws {
        try Self.write(value, to: url, userInfo: userInfo)
    }

    /// Encodes and writes atomically on the calling thread (`SessionsFileWriter` calls it off the actor).
    static func write(_ value: some Encodable, to url: URL, userInfo: [CodingUserInfoKey: any Sendable] = [:]) throws {
        let signpost = Perf.daemon.beginInterval(Perf.Name.stateWrite, id: Perf.daemon.makeSignpostID())
        defer { Perf.daemon.endInterval(Perf.Name.stateWrite, signpost) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = PercolatorJSON.encoder()
        encoder.userInfo.merge(userInfo) { _, new in new }
        try encoder.encode(value).write(to: url, options: .atomic)
    }
}
