import Foundation
import os
import PercolatorProtocol

/// Owns project registration and the session lifecycle (create, archive, reconcile).
public actor SessionManager {
    static let logger = Logger(subsystem: "dev.percolator.daemon", category: "sessions")

    let store: StateStore
    let worktrees: WorktreeService
    let configs: ProjectConfigs
    /// Computes `Project.settings` and keeps it in the store (#248).
    let projectSettings: ProjectSettingsService
    /// Watches every git project's two config files (`startConfigWatcher`); nil until started and after stopping.
    var configWatcher: ProjectConfigWatcher?
    /// Test seam: runs between a config-change refresh and its agent reconcile.
    var afterConfigRefresh: (@Sendable () async -> Void)?
    /// Test seam: runs before `flushToLocalFile` writes a key (a throw fails that write).
    var beforeLocalWrite: (@Sendable (ProjectSettingKey) throws -> Void)?
    let agents: AgentSupervisor
    private let terminals: TerminalSupervisor
    let accounts: AccountStore
    let paths: PercolatorPaths
    /// Settings of removed projects, restored when the folder is added again (#250).
    nonisolated let rememberedProjects: RememberedProjects
    let hostID: HostID
    /// Open `session.spawn` approvals (#699, `+Spawn`).
    let spawnApprovals: SpawnApprovals
    /// Spawns past their budget/concurrency check whose child isn't stored yet, per parent: counted with the stored children.
    var spawnReservations: [SessionID: Int] = [:]
    /// Child events waiting for their parent's next turn (#700, `+ChildEvents`).
    var childEvents: [SessionID: [ChildEvent]] = [:]
    /// Messages waiting for their recipient's next turn (#701, `+Messages`).
    var sessionMessages: [SessionID: [SessionMessage]] = [:]
    /// Messages the hop guard holds for the person, by id, with their arrival order and reasons.
    var heldMessages: [String: SessionMessage] = [:]
    var heldOrder: [String] = []
    var heldReasons: [String: String] = [:]
    /// Hops of the message-triggered turn each session is running now; absent = the turn is not a message's.
    var messageHops: [SessionID: Int] = [:]
    var messageGuard = MessageGuard()
    /// Time since an origin, for the hop guard's window (`ManualClock` in tests).
    let messageElapsed: @Sendable () -> Duration
    /// Message events go out in order through one serial chain.
    var messageEventTail: Task<Void, Never>?
    let now: @Sendable () -> Date
    private var busySessions: Set<SessionID> = []
    private(set) var shuttingDown = false
    /// A restart/quit waits for idle agents (#494, `SessionManager+Drain`): prompts queue and nothing new starts.
    var draining = false
    /// The turns `reconcile` found cut short by the previous daemon's end, for `continueInterruptedTurns` (#494).
    var interruptedAtStart: [InterruptedTurn] = []
    /// The held queues a cancelled drain sends on (#494), run off the cancel's answer.
    var heldQueueResume: Task<Void, Never>?
    /// Agents whose continuation (#494) runs with its mark set: only their settle clears a mark.
    var continuing: Set<AgentID> = []
    /// Agents whose Send now interrupted their turn, with the prompt it was for: that turn's end starts it whatever its
    /// outcome if still queued (`SessionManager+Queue`). Cleared by any dispatch and by the turn settling.
    var sendNowArmed: [AgentID: String] = [:]
    /// When each agent was last compacted by the context threshold (#905), for `autoCompactCooldown`.
    var autoCompactedAt: [AgentID: Date] = [:]
    /// Sessions whose guard queue work holds (a dispatch, a Send now, a prompt joining the queue): `claimForPrompt` waits.
    var queueOperations: Set<SessionID> = []
    /// Test seam: runs in `deliver` once it saw a turn running, before the prompt joins the queue.
    var afterTurnCheck: (@Sendable () async -> Void)?
    /// Sessions with terminal opens/restarts in flight. These share the session (any number at once) but exclude the
    /// exclusive operations (prompt, archive), which in turn exclude them.
    private var openingTerminals: [SessionID: Int] = [:]
    /// Internal work that must not be refused (a hand-off's exit notice, restart recovery) waiting for its session to be free.
    private var operationWaiters: [SessionID: [CheckedContinuation<Void, Never>]] = [:]
    /// Test seam: runs after archive stopped the agents and halted the terminals, before the final dirty recheck.
    private var afterStop: (@Sendable () async -> Void)?
    /// Test seam: runs with the target name after a rename found the branch free, right before git renames it.
    var beforeBranchRename: (@Sendable (String) async -> Void)?
    /// Test seam: runs after `armRetitle`'s checks, right before its store update.
    var beforeRetitleArm: (@Sendable () async -> Void)?
    /// The most candidates (the name, then `-2`…) a generated branch tries before `branchExists`; lowered by tests.
    var maxBranchSuffix = 100
    /// Names prompt-first sessions; nil names nothing (the placeholder stays, `namePending` until the next start).
    private(set) var namer: (any SessionNaming)?
    /// Projects with a create planning or making its worktree: creates in one project take turns there, so two of them
    /// can't both pick the same free slug (planning awaits git, and the actor is reentrant across those awaits).
    /// Touched only by `beginCreate`/`endCreate`.
    private var creatingIn: Set<ProjectID> = []
    private var createWaiters: [ProjectID: [CheckedContinuation<Void, Never>]] = [:]
    /// Test seam: runs in `forkSession` after the transcript is written, right before the source is re-checked and the fork inserted.
    var beforeForkInsert: (@Sendable () async -> Void)?
    /// Test seam: runs with the planned directory after a create planned its worktree, right before git makes it.
    var beforeWorktreeAdd: (@Sendable (URL) async -> Void)?
    /// Projects being removed (`removeProject`): creates there are refused `notFound`, as is a second removal.
    var removingProjects: Set<ProjectID> = []
    /// Creates in flight per project, from their project lookup to their end (`beginProjectCreate`): a removal waits them out.
    var projectCreates: [ProjectID: Int] = [:]
    var projectCreateWaiters: [ProjectID: [CheckedContinuation<Void, Never>]] = [:]
    /// Runs with every session id of a removed project once the removal is committed (the Daemon ends their diff streams
    /// and git watches).
    var sessionsRemoved: (@Sendable ([SessionID]) async -> Void)?
    /// Test seam: runs in `removeProject` with every guard held and the work stopped, right before the store commit.
    var beforeProjectCommit: (@Sendable () async -> Void)?
    /// Test seam: runs in `removeProject` after the entry is remembered, right before the store commit.
    var afterProjectRemembered: (@Sendable () async -> Void)?
    /// Test seam: replaces the volume's case rule in `addProject`'s path matching.
    var caseInsensitiveOverride: Bool?
    /// Test seam: runs in `restoreRememberedSettings` after the account/provider checks, before the update.
    var afterRestoreAccountCheck: (@Sendable () async -> Void)?
    /// Deletes a removed worktree's DerivedData and simulators, off the archive's answer path.
    let cleaner: (any WorktreeArtifactCleaning)?
    /// Where archive and project removal move a worktree before deleting it in the background (#606).
    var worktreeTrash: WorktreeTrash
    /// Per project, the newest background cleanup (prune, branch delete, trash deletion); each waits for the one before.
    var worktreeCleanups: [ProjectID: (token: UInt64, task: Task<Void, Never>)] = [:]
    var nextCleanupToken: UInt64 = 0
    /// Per project, the worktree pool's slots (#748), loaded lazily from `worktree-pool.json` (`+WorktreePool`).
    var worktreePools: [ProjectID: [WorktreePoolSlot]] = [:]
    /// The newest `Project.worktreePool` publish (#750); each waits for the one before (`schedulePoolCountsPublish`).
    var poolCountsTail: Task<Void, Never>?
    /// Slot paths removed from a pool since start: never a new slot's path again this run, since their background
    /// cleanup deletes DerivedData and simulators by path and would hit the new slot's.
    var retiredSlotPaths: Set<String> = []
    /// Test seam: runs in `removeProject` right before it waits for the project's pending cleanups.
    var beforeWorktreeCleanupWait: (@Sendable () async -> Void)?
    /// Applies `disk.disposable` (#801, `+DisposableSweep`).
    var disposableSweeper: DisposableSweeper
    /// Projects with a disposable sweep queued and not started: a second request rides on it.
    var pendingDisposableSweeps: Set<ProjectID> = []
    /// Per project, the newest disposable sweep; each waits for the cleanups queued before it and the sweep before it,
    /// but no cleanup waits for a sweep (`waitForWorktreeCleanups` holds unarchive's create slot).
    var disposableSweeps: [ProjectID: Task<Void, Never>] = [:]
    /// Trash entry names (#802) a cleanup or the startup sweep will delete: never an ownerless remnant. Claimed when moved
    /// into the trash, released once its deletion was tried.
    var ownedTrash: Set<String> = []
    /// The newest ownerless sweep (`+OwnerlessSweep`); each waits for the one before.
    var ownerlessSweep: Task<Void, Never>?
    /// An ownerless sweep is queued and not started: another request rides on it.
    var ownerlessSweepPending = false
    /// Worktree paths of xcslot tickets held or queued (`SlotMonitor.ticketWorktrees`); nil reads the store as unusable
    /// (no sweep). Unset (tests) = no tickets.
    var ticketWorktrees: (@Sendable () async -> [TicketPlace]?)?
    /// Reads volume free space for the low-space monitor (#803, `+LowSpace`).
    var volumeSpace: any VolumeSpaceReading = SystemVolumeSpace()
    /// The newest low-space check; each waits for the one before.
    var lowSpaceCheck: Task<Void, Never>?
    /// A low-space check is queued and not started: another request rides on it.
    var lowSpaceCheckPending = false
    /// Mount points reported low this episode (`disk.lowSpace` sent); dropped once the volume is above the threshold.
    var lowSpaceEpisodes: Set<String> = []
    /// `disk.usage` (#804, `+DiskUsage`): the newest scan per project, kept until the next one or the project's removal.
    var diskUsageCache: [ProjectID: DiskUsage] = [:]
    /// The scan running per project: a request meanwhile joins it.
    var diskUsageScans: [ProjectID: Task<DiskUsage, any Error>] = [:]
    /// Bumped by each `dropDiskUsage`: a scan started under an older generation answers but never fills the cache.
    var diskUsageGenerations: [ProjectID: Int] = [:]
    /// Requests that joined a running scan (test observation).
    var diskUsageJoins = 0
    /// Test seam: runs at the start of each scan.
    var diskScanHook: (@Sendable () async -> Void)?

    init(
        store: StateStore,
        worktrees: WorktreeService,
        configLoader: ConfigLoader,
        agents: AgentSupervisor,
        terminals: TerminalSupervisor,
        accounts: AccountStore,
        paths: PercolatorPaths,
        hostID: HostID,
        cleaner: (any WorktreeArtifactCleaning)? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        spawnClock: any Clock<Duration> = ContinuousClock(),
        messageElapsed: (@Sendable () -> Duration)? = nil
    ) {
        let origin = ContinuousClock.now
        self.messageElapsed = messageElapsed ?? { origin.duration(to: .now) }
        self.spawnApprovals = SpawnApprovals(publish: { await store.publishNotice($0) }, clock: spawnClock, now: now)
        self.cleaner = cleaner
        self.store = store
        self.worktrees = worktrees
        let configs = ProjectConfigs(loader: configLoader, worktrees: worktrees)
        self.configs = configs
        self.projectSettings = ProjectSettingsService(configs: configs, store: store)
        self.agents = agents
        self.terminals = terminals
        self.accounts = accounts
        self.paths = paths
        self.worktreeTrash = WorktreeTrash(root: paths.worktreeTrashRoot)
        self.disposableSweeper = DisposableSweeper(now: now)
        self.rememberedProjects = RememberedProjects(url: paths.rememberedProjectsFile)
        self.hostID = hostID
        self.now = now
    }

    /// Best-effort and unawaited: deleting a removed worktree's DerivedData and simulators never delays (or fails) the
    /// archive or project removal that removed it.
    func cleanArtifacts(ofRemovedWorktree path: String) {
        guard let cleaner else { return }
        Task { await cleaner.clean(worktree: path) }
    }

    // MARK: Projects

    public func addProject(path: String) async throws -> Project {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true).canonicalized
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ProtocolError(code: .invalidRequest, message: "Not a directory: \(url.path)")
        }
        let isGit = await worktrees.isRepository(url)
        let root = isGit ? try await mappingGitErrors { try await worktrees.repositoryRoot(url).canonicalized } : url
        // On a case-insensitive volume `/x/Foo` and `/x/foo` are one folder: reuse the stored project's spelling.
        let caseInsensitive = caseInsensitiveOverride ?? root.isOnCaseInsensitiveVolume
        let key = await store.projects.first { URL.pathsMatch($0.path, root.path, caseInsensitive: caseInsensitive) }?.path ?? root.path
        // Computed up front (one read, which also counts as the project's first refresh), so the first upsert of a new
        // project already carries its settings.
        let prototype = Project(id: ProjectID(host: hostID), name: root.lastPathComponent, path: root.path, isGitRepository: isGit, createdAt: now())
        // Watched before the read (as at daemon start), so an edit in between triggers a refresh instead of being missed.
        await configWatcher?.watch(prototype)
        let settings = await projectSettings.computeForNewProject(prototype)
        let project: Project
        do {
            project = try await store.addProject(at: key) {
                var project = prototype
                project.settings = settings
                return project
            }
        } catch {
            await configWatcher?.unwatch(prototype.id)
            await projectSettings.forget(prototype.id)
            throw error
        }
        if project.id != prototype.id {
            // Already registered: its settings are refreshed instead (and its own watch, if any, stays).
            await configWatcher?.unwatch(prototype.id)
            await configWatcher?.watch(project)
            await projectSettings.forget(prototype.id)
            await projectSettings.refresh(project.id)
        }
        // The stored project of this folder is being removed: handing it back would hand back a project about to vanish.
        let beingRemoved = ProtocolError(code: .sessionBusy, message: "\(project.name) is being removed; add it again once it's gone")
        guard !removingProjects.contains(project.id) else { throw beingRemoved }
        if project.id == prototype.id { await restoreRememberedSettings(for: project, root: root, caseInsensitive: caseInsensitive) }
        // A removal may have been marked, or even committed, while the settings restore (or the store hop) suspended: re-check
        // both after the last suspension, so a removed or vanishing project is never handed back.
        guard let current = await store.project(project.id), !removingProjects.contains(project.id) else { throw beingRemoved }
        return current
    }

    /// `sidebar.apply`: an atomic batch of sidebar ops; every client follows the `sidebar` event it publishes.
    public func applySidebar(_ params: SidebarApplyParams) async throws -> SidebarLayout {
        try await store.applySidebar(params.ops)
    }

    // MARK: Trust

    /// Evaluates now what the project's repo commits that needs approval, and where approval stands.
    public func projectTrust(_ target: ProjectTarget) async throws -> ProjectTrustStatus {
        guard let project = await store.project(target.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such project \(target.projectID)")
        }
        return await configs.trustStatus(for: project)
    }

    /// Approves the commands the repo has right now (`hash` must be the one the person was shown), or revokes approval
    /// (`hash` nil). Approving never applies anything the person hasn't seen: a repo that changed in between is refused.
    public func setProjectTrust(_ params: SetTrustParams) async throws -> Project {
        guard let project = await store.project(params.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such project \(params.projectID)")
        }
        // Approving what was shown pins each gate to its part of it: `.percolator.json` (+ a tracked local file) and an
        // untracked local file (#517). Revoking clears both.
        var hashes: (shared: String?, local: String?) = (nil, nil)
        // The approved Claude files' bytes, kept so a later review can show what changed (#744); read after the hash
        // check and kept only where they still hash to what was shown.
        var approvedFiles: (items: [TrustItem], contents: [String: Data])?
        if let hash = params.hash {
            let trust = await configs.layers(for: project).trust
            guard trust.hash == hash else {
                throw ProtocolError(code: .invalidRequest, message: "\(project.name)'s commands changed since they were shown; review them again")
            }
            hashes = (trust.shared.hash, trust.local.hash)
            let items = trust.items.filter(\.isClaudeFile)
            let root = URL(fileURLWithPath: project.path, isDirectory: true)
            approvedFiles = (items, await BlockingIO.runToCompletion { ClaudeProjectFiles.contents(root: root, matching: items) })
        }
        // Whether a gated value applies (`sharedApplied`, `userApplied`) follows the trust: one upsert carries both.
        // Running agents then pick up a gated value (`agent.permissionMode`) now applied or stripped.
        let sessions = await store.sessions(in: project.id)
        let previous: ResolvedConfig?
        do {
            previous = try await projectSettings.update(project.id) { [hashes] in
                $0.trustedConfigHash = hashes.shared
                $0.trustedLocalHash = hashes.local
            }.previous
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't save the project's trust: \(error.localizedDescription)")
        }
        await keepApprovedFiles(approvedFiles, of: project, trustHash: hashes.shared)
        // Without a refresh before this one, the config under the old trust (the stored `project`).
        let before: ResolvedConfig = if let previous { previous } else { await configs.config(for: project) }
        await reconcileAgents(previousConfig: before, sessions: sessions)
        guard let stored = await store.project(project.id) else {
            throw ProtocolError(code: .notFound, message: "No such project \(params.projectID)")
        }
        return stored
    }

    /// Records an approval's Claude files (`files`, pinned as `trustHash`), or forgets them on a revoke (nil). A failure
    /// only costs the next review its diff: trust is the hash, already saved.
    private func keepApprovedFiles(
        _ files: (items: [TrustItem], contents: [String: Data])?, of project: Project, trustHash: String?
    ) async {
        let copies = TrustedFileCopies(projectDirectory: paths.projectDirectory(project.id))
        let failure: String? = await BlockingIO.runToCompletion {
            do {
                if let files {
                    try copies.record(items: files.items, contents: files.contents, trustHash: trustHash)
                } else {
                    try copies.clear()
                }
                return nil
            } catch {
                return error.localizedDescription
            }
        }
        if let failure {
            Self.logger.error("Couldn't keep the approved Claude files of \(project.id.description, privacy: .public): \(failure, privacy: .public)")
        }
    }

    /// A re-pin moved the shared hash without changing the Claude files: their review copies follow it.
    func rebindApprovedFiles(of project: Project, from old: String?, to new: String?) async {
        let copies = TrustedFileCopies(projectDirectory: paths.projectDirectory(project.id))
        let failure: String? = await BlockingIO.runToCompletion {
            do {
                try copies.rebind(from: old, to: new)
                return nil
            } catch {
                return error.localizedDescription
            }
        }
        if let failure {
            Self.logger.error("Couldn't move the approved Claude files of \(project.id.description, privacy: .public): \(failure, privacy: .public)")
        }
    }

    /// `project.trustFile`: one Claude project file a trust review lists, now and as last approved (#744).
    public func projectTrustFile(_ params: TrustFileParams) async throws -> TrustFile {
        guard let project = await store.project(params.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such project \(params.projectID)")
        }
        guard ClaudeProjectFiles.paths.contains(params.file) else {
            throw ProtocolError(code: .invalidRequest, message: "\(params.file) isn't a file trust reviews")
        }
        let root = URL(fileURLWithPath: project.path, isDirectory: true)
        let copies = TrustedFileCopies(projectDirectory: paths.projectDirectory(project.id))
        // A project with no approval has no approved version, whatever a stale record says; a record is read only for
        // the hash it was written for.
        let approved = project.trustedConfigHash != nil || project.trustedLocalHash != nil
        let trustHash = project.trustedConfigHash
        return await BlockingIO.runToCompletion {
            TrustFile(
                file: params.file, current: ClaudeProjectFiles.review(root: root, path: params.file),
                approved: approved ? copies.approved(params.file, trustHash: trustHash) : nil
            )
        }
    }

    // MARK: Agent settings

    /// Refuses `settings` the provider doesn't accept (`invalidRequest`), or any for a provider not registered here
    /// (`providerUnavailable`). A registered provider whose binary is missing still validates: what it accepts doesn't
    /// depend on it. Empty settings (a clear) always pass, so a pick or default can be cleared for an agent or project
    /// whose provider is no longer registered.
    func validateSettings(_ settings: AgentSettings, provider id: ProviderID, project: Project?) async throws {
        guard !settings.isEmpty else { return }
        guard let provider = await agents.registeredProviderInfo(id, project: project) else {
            throw ProtocolError(code: .providerUnavailable, message: ProviderInfo.unknown(id).unavailableReason ?? "Unknown provider")
        }
        if let reason = settings.validationError(for: provider) {
            throw ProtocolError(code: .invalidRequest, message: "Invalid agent settings: \(reason)")
        }
    }

    /// Replaces the agent's own model/effort/mode (all nil clears them). Stored and published first, under the session's
    /// operation guard (waited for, never refused as busy); then, outside it, the agent is reconciled (queued behind any
    /// reconcile still in flight for it): a running Claude gets the fields whose resolved value changed since its launch.
    /// In terminal mode nothing is sent: the next TUI launch and the return to the rendered view use the resolved flags.
    /// Answers the agent once the change has been applied.
    public func setAgentSettings(_ params: SetAgentSettingsParams) async throws -> Agent {
        guard let session = await store.session(containingAgent: params.agentID),
              let agent = session.agents.first(where: { $0.id == params.agentID }) else {
            throw ProtocolError(code: .notFound, message: "No such agent \(params.agentID)")
        }
        // Checked against what the agent's own provider accepts.
        try await validateSettings(params.settings, provider: agent.resolvedProvider, project: await store.project(session.projectID))
        let (stored, pending) = try await storeAgentSettings(params, in: session.id)
        await pending?.value
        return await store.session(session.id)?.agents.first { $0.id == params.agentID } ?? stored
    }

    private func storeAgentSettings(_ params: SetAgentSettingsParams, in sessionID: SessionID) async throws -> (Agent, Task<Void, Never>?) {
        // Waits out a prompt's launch, a terminal open or another pick instead of refusing: the pick then rides the
        // launch's flags or is applied live once Claude runs.
        await waitForOperation(on: sessionID)
        defer { endOperation(on: sessionID) }
        // Re-read under the guard: an archive may have completed since the lookup.
        guard let current = await store.session(sessionID), let agent = current.agents.first(where: { $0.id == params.agentID }) else {
            throw ProtocolError(code: .notFound, message: "No such agent \(params.agentID)")
        }
        guard current.status != .archived else {
            throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived")
        }
        let settings = params.settings.isEmpty ? nil : params.settings
        // What the agent resolved to before this write (under the guard, so no other pick moves it meanwhile): with no
        // runner to say (after a restart), it tells the reconcile which fields changed.
        var previous: AgentSettings?
        if let project = await store.project(current.projectID) {
            let config = await configs.config(for: project)
            previous = await agents.resolvedSettings(for: agent, config: config)
        }
        let updated: Session
        do {
            updated = try await store.updateSession(sessionID) { session in
                guard let index = session.agents.firstIndex(where: { $0.id == params.agentID }) else { return }
                session.agents[index].settings = settings
            }
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't save the agent's settings: \(error.localizedDescription)")
        }
        let stored = updated.agents.first { $0.id == params.agentID } ?? agent
        guard stored.mode == .rendered else {
            // Nothing runs it now; the reconcile at the hand-off's end compares against what it resolved to before.
            await agents.noteSettingsBaseline(params.agentID, previous)
            return (stored, nil)
        }
        // The reconcile reads what is stored when it runs, so it can't apply a stale diff.
        return (stored, await agents.scheduleReconcile(agent: params.agentID, session: sessionID, previous: previous))
    }

    /// After the project's config (its layered settings) or default provider changed from `previousConfig` (its config
    /// then): every non-archived, rendered agent in `sessions` (read before the write) is reconciled with what is stored
    /// now. Returns once the changes have been applied.
    func reconcileAgents(previousConfig: ResolvedConfig, sessions: [Session]) async {
        var pending: [Task<Void, Never>] = []
        for session in sessions where session.status != .archived {
            for agent in session.agents where agent.mode == .rendered {
                // Only consulted when nothing records what the agent last resolved to (after a restart).
                let previous = await agents.resolvedSettings(for: agent, config: previousConfig)
                pending.append(await agents.scheduleReconcile(agent: agent.id, session: session.id, previous: previous))
            }
        }
        for task in pending { await task.value }
    }

    // MARK: Sessions

    func setNamer(_ namer: (any SessionNaming)?) { self.namer = namer }

    func setBeforeForkInsertForTesting(_ hook: (@Sendable () async -> Void)?) { beforeForkInsert = hook }
    func setBeforeWorktreeAddForTesting(_ hook: (@Sendable (URL) async -> Void)?) { beforeWorktreeAdd = hook }

    /// Waits for the project's create slot (FIFO-ish; a waiter re-checks once woken). Pair with `endCreate(in:)` in a `defer`.
    func beginCreate(in project: ProjectID) async {
        while creatingIn.contains(project) {
            await withCheckedContinuation { createWaiters[project, default: []].append($0) }
        }
        creatingIn.insert(project)
    }

    func endCreate(in project: ProjectID) {
        creatingIn.remove(project)
        guard var waiters = createWaiters[project], !waiters.isEmpty else { return }
        let next = waiters.removeFirst()
        createWaiters[project] = waiters.isEmpty ? nil : waiters
        next.resume()
    }

    /// Claims `id` for one operation; a concurrent one gets `sessionBusy`. Pair with `endOperation(on:)` in a `defer`.
    func beginOperation(on id: SessionID) async throws {
        guard !busySessions.contains(id), openingTerminals[id] == nil else { throw await busyError(id) }
        busySessions.insert(id)
    }

    /// Sessions an operation holds now (a prompt starting a turn, an archive, …): a drain waits for them (#494).
    var sessionsInOperation: Set<SessionID> { busySessions }

    func endOperation(on id: SessionID) {
        busySessions.remove(id)
        wakeWaiters(on: id)
    }

    /// Like `beginOperation`, but waits for the session to be free instead of failing. Pair with `endOperation(on:)`.
    func waitForOperation(on id: SessionID) async {
        while busySessions.contains(id) || openingTerminals[id] != nil {
            await withCheckedContinuation { operationWaiters[id, default: []].append($0) }
        }
        busySessions.insert(id)
    }

    /// Wakes everything waiting for the session once it is free; each waiter checks again and claims it or waits on.
    private func wakeWaiters(on id: SessionID) {
        guard !busySessions.contains(id), openingTerminals[id] == nil, let waiters = operationWaiters.removeValue(forKey: id) else { return }
        for waiter in waiters { waiter.resume() }
    }

    /// Called when the daemon starts stopping: hand-offs no longer end (their terminals stay `running` on disk to be restored).
    func beginShutdown() { shuttingDown = true }

    func operationWaiterCount(_ id: SessionID) -> Int { operationWaiters[id]?.count ?? 0 }

    /// Shared claim for terminal opens and restarts: refused only while an exclusive operation holds the session, so an app
    /// restoring its layout can open several terminals at once. Pair with `endTerminalWork(on:)` in a `defer`.
    private func beginTerminalWork(on id: SessionID) async throws {
        guard !busySessions.contains(id) else { throw await busyError(id) }
        openingTerminals[id, default: 0] += 1
    }

    private func endTerminalWork(on id: SessionID) {
        guard let count = openingTerminals[id] else { return }
        openingTerminals[id] = count > 1 ? count - 1 : nil
        wakeWaiters(on: id)
    }

    private func busyError(_ id: SessionID) async -> ProtocolError {
        let name = await store.session(id)?.name ?? "\(id)"
        return ProtocolError(code: .sessionBusy, message: "\(name) is busy with another operation")
    }

    public func applyLayout(_ params: LayoutApplyParams) async throws -> Session {
        guard let current = await store.session(params.sessionID) else {
            throw ProtocolError(code: .notFound, message: "No such session \(params.sessionID)")
        }
        guard current.status != .archived else {
            throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived")
        }
        guard !params.ops.isEmpty, params.ops.count <= LayoutApplyParams.maxOps else {
            throw ProtocolError(code: .invalidRequest, message: "layout.apply takes 1 to \(LayoutApplyParams.maxOps) ops")
        }
        return try await store.applyLayout(params.ops, to: params.sessionID)
    }

    /// `layout.reveal` (#67): checks and publishing in `StateStore.revealTab` (one actor turn, so an archive can't slip in).
    public func revealTab(_ params: LayoutRevealParams) async throws -> Session {
        try await store.revealTab(params.surface, in: params.sessionID)
    }

    /// A client is showing the session: clears its unread flag. Idempotent (no change publishes nothing). An archived
    /// session is returned untouched: archiving cleared its flag already, and nothing writes to it any more.
    public func markSeen(_ target: SessionTarget) async throws -> Session {
        guard let current = await store.session(target.sessionID) else {
            throw ProtocolError(code: .notFound, message: "No such session \(target.sessionID)")
        }
        if current.status == .archived { return current }
        // A turn's unread still held for its background work (#747) is seen too.
        await agents.dropHeldUnread(session: target.sessionID)
        do {
            // Checked again inside the store: an archive may have committed since the read above.
            return try await store.updateSession(target.sessionID) { if $0.status != .archived { $0.unread = false } }
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't save the session: \(error.localizedDescription)")
        }
    }

    public func archiveSession(_ params: SessionArchiveParams) async throws -> Session {
        let archived = try await archive(params)
        // A name still being generated would be dropped anyway (an archived session isn't renamed): stop spending on it.
        if archived.status == .archived {
            await namer?.cancel(session: archived.id)
            dropChildEvents(of: archived.id)
            await detachChildren(of: archived.id)
            dropMessages(of: archived.id)
        }
        return archived
    }

    /// What an `ifIdle` archive would cut short (#836), named for the refusal; nil when nothing runs.
    private func runningWork(in session: Session) async -> String? {
        if await agents.isBusy(session.agents.map(\.id)) { return "The agent's turn" }
        if session.agents.contains(where: { ($0.runningTasks ?? 0) > 0 }) { return "A background task" }
        return await terminals.runningJobs(session.terminals.map(\.id)).first.map { "\($0.name)'s job" }
    }

    private func archive(_ params: SessionArchiveParams) async throws -> Session {
        guard await store.session(params.sessionID) != nil else {
            throw ProtocolError(code: .notFound, message: "No such session \(params.sessionID)")
        }
        try await beginOperation(on: params.sessionID)
        defer { endOperation(on: params.sessionID) }
        // Re-read under the guard: a rename (the namer's, say) may have moved the branch since the lookup.
        guard let session = await store.session(params.sessionID), let project = await store.project(session.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such session \(params.sessionID)")
        }
        // Already archived: nothing to do, and no git checks that could fail on a gone worktree.
        if session.status == .archived { return session }
        let agentIDs = session.agents.map(\.id)
        // A working agent is never killed by a plain archive; `force` (which also discards changes) or `stopWork` (#836)
        // is the explicit way to stop its turn.
        if !params.force, params.stopWork != true {
            if params.ifIdle == true {
                // `ifIdle` (#836): a client archiving without asking. Running work makes it ask first: a working agent, an
                // agent's background task (a build or test run outliving its turn), a job in a terminal.
                if let running = await runningWork(in: session) {
                    throw ProtocolError(code: .workRunning, message: "\(running) in \(session.name) is still running.")
                }
            } else if await agents.isBusy(agentIDs) {
                throw ProtocolError(code: .sessionBusy, message: "\(session.name)'s agent is working; interrupt it first or force-archive.")
            }
        }
        // Trashed (#606): prune, branch delete and the deletion run after the reply, also when the commit below throws
        // (the folder is gone either way).
        var pendingCleanup: WorktreeCleanup?
        // Once committed, the project's `disk.disposable` rules run after this archive's cleanup and prune (#801), then a
        // low-space check (#803).
        var committed = false
        defer {
            if let pendingCleanup { scheduleWorktreeCleanup(pendingCleanup, in: session.projectID) }
            if committed {
                scheduleDisposableSweep(session.projectID)
                scheduleOwnerlessSweep()
                // And free space is checked again (#803).
                requestLowSpaceCheck()
            }
        }
        // A pool slot (#748) is released whatever `removeWorktree` says; with reuse off it is removed like any worktree.
        var slotPath: String?
        if case let .worktree(path, _, _, true) = session.workspace, poolSlot(at: path, in: session.projectID) != nil { slotPath = path }
        let releasing = if slotPath != nil { await configs.config(for: project).worktreeReuse.enabled } else { false }
        var released: String?
        if releasing, let slotPath, case let .worktree(_, storedBranch, baseRef, _) = session.workspace,
           await sharingSession(slotPath, by: session) == nil {
            released = try await releaseArchivedSlot(
                of: session, project: project, path: slotPath, branch: storedBranch, baseRef: baseRef, force: params.force,
                cleanup: &pendingCleanup
            )
        } else if releasing {
            // Another live session works in the slot: it stays held by that session; nothing is removed.
            await agents.stop(agentIDs)
        } else if params.removeWorktree, case let .worktree(path, storedBranch, baseRef, owned) = session.workspace, owned {
            // Owned with a nil baseRef is a worktree whose branch isn't ours (an existing branch's, or one the worktree
            // switched to): the worktree goes, the branch is the person's. With no branch (detached HEAD) only the
            // worktree goes.
            let repository = URL(fileURLWithPath: project.path, isDirectory: true)
            let worktree = URL(fileURLWithPath: path, isDirectory: true)
            // Another live session working in this worktree (it adopted it) would lose its workspace; not even `force` overrides that.
            if let sharing = await sharingSession(path, by: session) {
                throw ProtocolError(
                    code: .invalidRequest,
                    message: "\(sharing.name) is also working in \(session.name)'s worktree; archive it first or keep the worktree."
                )
            }
            try await mappingGitErrors {
                // A branch deleted outside Percolator is already gone: nothing to check as merged, nothing to delete.
                // A branch that isn't ours is neither checked nor deleted: its commits stay on it.
                let branch = try await ownedBranch(repository: repository, branch: storedBranch, baseRef: baseRef)
                // Read-only refusals first, with the agents untouched: a refused archive must not kill anything,
                // and a failure must not leave the worktree removed but the session un-archived.
                // The tip found merged: a commit landing after this check keeps the branch (`deleteBranch(verifiedTip:)`).
                var verifiedTip: String?
                if !params.force {
                    switch try await worktreeState(repository: repository, worktree: worktree, branch: branch, baseRef: baseRef) {
                    case .unmerged:
                        throw ProtocolError(code: .branchUnmerged, message: "\(session.name)'s branch \(storedBranch ?? "") has unmerged commits")
                    case .dirty:
                        throw ProtocolError(code: .workspaceDirty, message: "\(session.name) has uncommitted changes")
                    case let .clean(tip):
                        verifiedTip = tip
                    }
                }
                // Nothing may keep editing the workspace while it is removed. Idle agents lose nothing here. The terminals'
                // processes are killed but stay listed (as exited, scrollback kept) until the archive commits below.
                await agents.stop(agentIDs)
                await haltTerminals(of: session.id)
                await afterStop?()
                // An idle Claude's background shell may have written since the check above. If so the agents are
                // already stopped (acceptable: they resume on the next prompt) and the terminal shells are dead
                // (their running commands are lost, their scrollback and listing are kept), but nothing has been removed.
                if !params.force, try await worktreeState(repository: repository, worktree: worktree, branch: nil, baseRef: nil) == .dirty {
                    throw ProtocolError(code: .workspaceDirty, message: "\(session.name) has uncommitted changes")
                }
                pendingCleanup = try await takeArchivedWorktree(
                    of: session, repository: repository, worktree: worktree, branch: branch, verifiedTip: verifiedTip, force: params.force
                )
            }
        } else {
            await agents.stop(agentIDs)
        }
        let timestamp = now()
        // Re-read inside the store: the git work above awaited, so `session` may be stale.
        let archived = try await store.updateSession(session.id) {
            $0.status = .archived
            $0.lastActivityAt = timestamp
            $0.unread = false
            // An archived session is never renamed again, and unarchive must not bring a re-title back (#303).
            $0.retitle = nil
            // A hand-off ends with the archive: its terminal goes below and `forget` stops its mirror.
            // Its tasks ended with its agents, and the archived session is never updated again to say so.
            for index in $0.agents.indices {
                $0.agents[index].mode = .rendered
                $0.agents[index].runningTasks = nil
            }
        }
        committed = true
        // Only once committed is the slot free to take; the pool's cap applies from here.
        if let released {
            markSlotReleased(released, in: session.projectID)
            await pruneSlots(of: project, sweep: false)
        } else if let slotPath, !releasing {
            // Reuse off: the folder (removed above, or kept for the session) is no pool slot any more.
            await dropPoolSlot(at: slotPath)
        }
        // Only now that the archive is committed do the terminals go: a refusal or failure above leaves them listed.
        await stopTerminals(of: session.id)
        // Only once committed: a refused or failed archive keeps the agents' conversations and runners.
        await agents.forget(agentIDs)
        return try await store.updateSession(archived.id) { _ in }
    }

    /// Another non-archived session of the project working in `path` (it adopted the worktree), if any.
    func sharingSession(_ path: String, by session: Session) async -> Session? {
        let target = URL(fileURLWithPath: path, isDirectory: true).canonicalized.path
        return await store.snapshot.sessions.first { other in
            guard other.id != session.id, other.projectID == session.projectID, other.status != .archived,
                  case let .worktree(otherPath, _, _, _) = other.workspace else { return false }
            return URL(fileURLWithPath: otherPath, isDirectory: true).canonicalized.path == target
        }
    }

    /// Archive's half of a pool slot release (#748), before the commit: uncommitted changes refuse (`workspaceDirty`)
    /// unless `force`; an unmerged branch never refuses (it is kept). Stops the work, detaches the slot (`releaseSlot`) and
    /// returns its path for `markSlotReleased` after the commit. A slot that can't be detached leaves the pool and is
    /// trashed like a per-session worktree (merged owned branch deleted, any other kept); nil then.
    private func releaseArchivedSlot(
        of session: Session, project: Project, path: String, branch storedBranch: String?, baseRef: String?, force: Bool,
        cleanup: inout WorktreeCleanup?
    ) async throws -> String? {
        let repository = URL(fileURLWithPath: project.path, isDirectory: true)
        let worktree = URL(fileURLWithPath: path, isDirectory: true)
        let agentIDs = session.agents.map(\.id)
        return try await mappingGitErrors {
            if !force, try await worktreeState(repository: repository, worktree: worktree, branch: nil, baseRef: nil) == .dirty {
                throw ProtocolError(code: .workspaceDirty, message: "\(session.name) has uncommitted changes")
            }
            await agents.stop(agentIDs)
            await haltTerminals(of: session.id)
            await afterStop?()
            if !force, try await worktreeState(repository: repository, worktree: worktree, branch: nil, baseRef: nil) == .dirty {
                throw ProtocolError(code: .workspaceDirty, message: "\(session.name) has uncommitted changes")
            }
            let result = try await releaseSlot(of: session, project: project, worktree: worktree, branch: storedBranch, baseRef: baseRef, force: force)
            if result.released {
                cleanup = result.cleanup
                return path
            }
            await dropPoolSlot(at: path)
            let merged = result.cleanup
            cleanup = try await takeArchivedWorktree(
                of: session, repository: repository, worktree: worktree, branch: merged?.branch, verifiedTip: merged?.verifiedTip, force: force
            )
            return nil
        }
    }

    /// Brings an archived session back as idle and seen. Its agents start on the next prompt (archive forgot them).
    /// A session whose pool slot went back to the pool gets its branch checked out again (`recheckOutIfReleased`, #749).
    /// `worktreeMissing` when that fails, or when another owned worktree is gone (removed by the archive or since): it
    /// stays archived, nothing recreates a per-session worktree. A pin to an account removed since is cleared (the default account), never refused.
    public func unarchiveSession(_ target: SessionTarget) async throws -> Session {
        guard await store.session(target.sessionID) != nil else {
            throw ProtocolError(code: .notFound, message: "No such session \(target.sessionID)")
        }
        try await beginOperation(on: target.sessionID)
        defer { endOperation(on: target.sessionID) }
        guard let session = await store.session(target.sessionID) else {
            throw ProtocolError(code: .notFound, message: "No such session \(target.sessionID)")
        }
        // A home is never archived, so this also refuses it.
        guard session.status == .archived else {
            throw ProtocolError(code: .invalidRequest, message: "\(session.name) isn't archived.")
        }
        // A released pool slot (#748) is free or another session's now (`slotReleased`): the branch is checked out again
        // (#749), committed with the status below. A slot no live session owns, still on the branch, comes back as is.
        let recheckout = try await recheckOutIfReleased(session)
        if recheckout == nil, case let .worktree(path, _, _, owned) = session.workspace, owned, !FileManager.default.fileExists(atPath: path) {
            throw ProtocolError(code: .worktreeMissing, message: "\(session.name)'s worktree was removed, so it can't be restored.")
        }
        // The registry, not `account(_:)`: an account mid-removal whose removal then fails must keep its pin.
        let stalePin: Bool
        if let pin = session.accountID, !Account.isSystem(pin) {
            stalePin = await !accounts.list().contains { $0.id == pin }
        } else {
            stalePin = false
        }
        let timestamp = now()
        let restored: Session
        do {
            // Leaving `.archived` writes at once and throws a failed write: a re-checkout is then undone. The guard below
            // never returns early (this holds the session's operation guard; every status change takes it).
            restored = try await store.updateSession(session.id) { [workspace = recheckout?.workspace] in
                guard $0.status == .archived else { return }
                $0.status = .idle
                $0.lastActivityAt = timestamp
                $0.unread = false
                if let workspace { $0.workspace = workspace }
                if stalePin { $0.accountID = nil }
            }
        } catch {
            if let recheckout { await undoRecheckout(recheckout, of: session) }
            throw Self.unarchiveSaveError(error, session: session.id)
        }
        // In another folder now: the agents' conversations must resume from there.
        if let recheckout, recheckout.workspace != session.workspace, let project = await store.project(session.projectID) {
            await agents.relocateConversations(of: restored, project: project)
        }
        return restored
    }

    /// A session gone between the guard and the commit is `notFound`, like one gone before; any other failure is internal.
    static func unarchiveSaveError(_ error: any Error, session id: SessionID) -> ProtocolError {
        if case StateError.unknownSession = error { return ProtocolError(code: .notFound, message: "No such session \(id)") }
        return ProtocolError(code: .internalError, message: "Couldn't save the session: \(error.localizedDescription)")
    }

    /// Kills the session's terminal processes but keeps them listed (exited), so a refused archive loses no more than the
    /// running shells. Same guard reasoning as `stopTerminals`.
    private func haltTerminals(of id: SessionID) async {
        guard let current = await store.session(id) else { return }
        await terminals.halt(current.terminals.map(\.id))
    }

    /// Kills the session's terminals (running or not). Reads the list now, under the operation guard: `open` takes the same
    /// guard, so nothing can be added between this read and the archive, and the caller's earlier copy may be stale.
    func stopTerminals(of id: SessionID) async {
        guard let current = await store.session(id) else { return }
        await terminals.stop(current.terminals.map(\.id))
    }

    func setAfterConfigRefreshForTesting(_ hook: (@Sendable () async -> Void)?) { afterConfigRefresh = hook }

    func setBeforeLocalWriteForTesting(_ hook: (@Sendable (ProjectSettingKey) throws -> Void)?) { beforeLocalWrite = hook }

    func setAfterStopForTesting(_ hook: (@Sendable () async -> Void)?) { afterStop = hook }

    /// Starts a turn on `params.agentID`, or queues the prompt while a turn runs or others are queued (`deliver`). Returns once
    /// Claude has the prompt, or once it is queued; progress arrives as events.
    public func prompt(_ params: AgentPromptParams) async throws {
        let attachments = params.attachments ?? []
        try Self.validateAttachmentList(attachments)
        guard !attachments.isEmpty || !params.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ProtocolError(code: .invalidRequest, message: "The prompt is empty")
        }
        guard let session = await store.session(containingAgent: params.agentID) else {
            throw ProtocolError(code: .notFound, message: "No such agent \(params.agentID)")
        }
        try await claimForPrompt(params.agentID, in: session)
        defer { endOperation(on: session.id) }
        // Re-read under the guard: an archive may have completed since the lookup.
        guard let current = await store.session(session.id), let project = await store.project(current.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such agent \(params.agentID)")
        }
        switch current.status {
        case .archived:
            throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived")
        case .missing:
            throw ProtocolError(code: .invalidRequest, message: "\(current.name)'s workspace is missing")
        default:
            break
        }
        if current.agents.first(where: { $0.id == params.agentID })?.mode == .terminal {
            throw ProtocolError(code: .inTerminal, message: "\(current.name)'s conversation is open in a terminal; return to the rendered view first.")
        }
        let checked = try await agents.checkAttachments(attachments, agent: params.agentID, in: current)
        try await deliver(params.text, attachments: checked, agent: params.agentID, in: current, project: project)
    }

    /// Opens a terminal in the session's workspace. Takes the shared terminal guard: concurrent opens in one session are
    /// fine, but it can't interleave with an archive or a prompt.
    public func openTerminal(_ params: TerminalOpenParams) async throws -> TerminalInfo {
        guard let session = await store.session(params.sessionID), await store.project(session.projectID) != nil else {
            throw ProtocolError(code: .notFound, message: "No such session \(params.sessionID)")
        }
        try await beginTerminalWork(on: session.id)
        defer { endTerminalWork(on: session.id) }
        // Re-read under the guard: an archive may have completed since the lookup.
        guard let current = await store.session(session.id), let project = await store.project(current.projectID) else {
            throw ProtocolError(code: .invalidRequest, message: "No such session \(params.sessionID)")
        }
        guard current.status != .archived else {
            throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived")
        }
        return try await terminals.open(params, session: current, project: project)
    }

    /// Starts a new shell for an exited terminal (same guard as `openTerminal`).
    public func restartTerminal(_ params: TerminalRestartParams) async throws -> TerminalInfo {
        guard let session = await store.session(containingTerminal: params.terminalID) else {
            throw ProtocolError(code: .notFound, message: "No such terminal \(params.terminalID)")
        }
        try await beginTerminalWork(on: session.id)
        defer { endTerminalWork(on: session.id) }
        guard let current = await store.session(session.id), let project = await store.project(current.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such terminal \(params.terminalID)")
        }
        guard current.status != .archived else {
            throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived")
        }
        // An agent's terminal runs `claude --resume`: only while the agent is handed off to it, never next to a structured run.
        if let agent = current.terminals.first(where: { $0.id == params.terminalID })?.agentID,
           current.agents.first(where: { $0.id == agent })?.mode != .terminal {
            throw ProtocolError(code: .invalidRequest, message: "This terminal's conversation is back in the rendered view; open it in a terminal again.")
        }
        return try await terminals.restart(params.terminalID, cols: params.cols, rows: params.rows, session: current, project: project)
    }

    // MARK: Hand-off

    /// Ties the terminal supervisor to the hand-off: an agent terminal that exits by itself ends its hand-off, and a restored
    /// or restarted one runs the resume command built again (refused unless its agent is still handed off to it). Call once,
    /// before terminals are restored.
    func installTerminalHooks() async {
        await terminals.setAgentTerminalExitHandler { [weak self] agent, terminal in
            await self?.handoffEnded(agent: agent, terminal: terminal)
        }
        await terminals.setAgentCommandProvider { [agents] agentID, session, project in
            guard let agent = session.agents.first(where: { $0.id == agentID }), agent.mode == .terminal else {
                throw ProtocolError(code: .invalidRequest, message: "its conversation is back in the rendered view")
            }
            return try await agents.terminalCommand(for: agent, in: session, project: project)
        }
    }

    /// Moves the agent's conversation into a terminal running `claude --resume`: stops its structured process (a running turn
    /// only with `interrupt`), starts the TUI in a terminal tab and keeps the rendered view current from Claude's transcript.
    public func openAgentInTerminal(_ params: OpenInTerminalParams) async throws -> TerminalInfo {
        guard let session = await store.session(containingAgent: params.agentID) else {
            throw ProtocolError(code: .notFound, message: "No such agent \(params.agentID)")
        }
        try await beginOperation(on: session.id)
        defer { endOperation(on: session.id) }
        // Re-read under the guard; the agent belongs to this session by construction.
        guard let current = await store.session(session.id), let project = await store.project(current.projectID),
              let agent = current.agents.first(where: { $0.id == params.agentID }) else {
            throw ProtocolError(code: .notFound, message: "No such agent \(params.agentID)")
        }
        switch current.status {
        case .archived: throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived")
        case .missing: throw ProtocolError(code: .invalidRequest, message: "\(current.name)'s workspace is missing")
        default: break
        }
        guard agent.mode == .rendered else {
            throw ProtocolError(code: .invalidRequest, message: "\(current.name)'s conversation is already open in a terminal")
        }
        // Everything that can fail without side effects comes first.
        guard params.cols > 0, params.rows > 0 else {
            throw ProtocolError(code: .invalidRequest, message: "Terminal size must be at least 1x1")
        }
        guard current.terminals.count < TerminalLaunch.maxTerminalsPerSession else {
            throw ProtocolError(code: .invalidRequest, message: "\(current.name) already has \(TerminalLaunch.maxTerminalsPerSession) terminals")
        }
        let program = try await agents.terminalCommand(for: agent, in: current, project: project)
        let handedOff: Session
        do {
            if await agents.isBusy([agent.id]), !params.interrupt {
                throw ProtocolError(code: .turnActive, message: "\(current.name)'s agent is working; handing off ends its turn.")
            }
            // The structured process stops here (a running turn ends, leaving the session idle); the TUI continues from what
            // Claude saved. Prompts are refused from the mode change on, and the operation guard holds them off until then.
            await agents.stop([agent.id])
            // Handed off on disk before the TUI exists: a crash from here on leaves a hand-off whose terminal is missing (the
            // next start ends it), never a restored TUI next to an agent that takes prompts.
            handedOff = try await setMode(.terminal, of: agent.id, in: current.id)
        } catch {
            // Refused before the TUI ran: the MCP token and config file `terminalCommand` made for it go now.
            await agents.releaseHandoffGrant(agent.id)
            throw error
        }
        // The mirror seeds the conversation and then follows the transcript from its current end, so it must be in place
        // before the TUI can write anything.
        await agents.startMirroring(agent.id, in: handedOff, project: project)
        do {
            return try await terminals.openHandoff(
                agent: agent.id, program: program, cols: params.cols, rows: params.rows, session: handedOff, project: project
            )
        } catch {
            await agents.stopMirroring(agent.id)
            _ = try? await setMode(.rendered, of: agent.id, in: current.id)
            throw error
        }
    }

    /// Ends the hand-off: kills the TUI, removes its terminal and makes the agent rendered again. Idempotent.
    public func returnAgentToRendered(_ target: AgentTarget) async throws -> Session {
        guard let session = await store.session(containingAgent: target.agentID) else {
            throw ProtocolError(code: .notFound, message: "No such agent \(target.agentID)")
        }
        try await beginOperation(on: session.id)
        defer { endOperation(on: session.id) }
        guard let current = await store.session(session.id), let agent = current.agents.first(where: { $0.id == target.agentID }) else {
            throw ProtocolError(code: .notFound, message: "No such agent \(target.agentID)")
        }
        guard agent.mode == .terminal else { return current }
        await endHandoff(agent.id, terminal: current.terminals.first { $0.agentID == agent.id }, in: current.id)
        guard let returned = await store.session(current.id) else {
            throw ProtocolError(code: .notFound, message: "No such agent \(target.agentID)")
        }
        return returned
    }

    /// Closes a terminal. The terminal of an agent's hand-off is that agent returning to the rendered view.
    public func closeTerminal(_ id: TerminalID) async throws {
        guard let session = await store.session(containingTerminal: id), session.terminals.contains(where: { $0.id == id && $0.agentID != nil }) else {
            try await terminals.close(id)
            return
        }
        // An explicit close can't be honoured while stopping (the hand-off stays for the next start): say so.
        guard !shuttingDown else { throw ProtocolError(code: .internalError, message: "percolatord is shutting down") }
        // Waits for a busy session rather than failing: the person asked for the terminal to go.
        await waitForOperation(on: session.id)
        defer { endOperation(on: session.id) }
        // Shutdown may have begun while this waited: the hand-off stays for the next start.
        guard !shuttingDown else { throw ProtocolError(code: .internalError, message: "percolatord is shutting down") }
        guard let current = await store.session(session.id), let terminal = current.terminals.first(where: { $0.id == id }) else {
            throw ProtocolError(code: .notFound, message: "No such terminal \(id)")
        }
        guard let agent = terminal.agentID, current.agents.first(where: { $0.id == agent })?.mode == .terminal else {
            // Its hand-off is over already (a leftover): an ordinary close.
            try await terminals.close(id)
            return
        }
        await endHandoff(agent, terminal: terminal, in: current.id)
    }

    /// The TUI of a hand-off exited by itself (`TerminalSupervisor`'s exit handler): its terminal goes away and the agent is
    /// rendered again. Waits for the session rather than being refused, and changes nothing if the notice is stale: the
    /// terminal was restarted meanwhile, or the hand-off already ended (a later one may be running).
    func handoffEnded(agent agentID: AgentID, terminal terminalID: TerminalID) async {
        guard !shuttingDown, let session = await store.session(containingAgent: agentID) else { return }
        await waitForOperation(on: session.id)
        defer { endOperation(on: session.id) }
        guard !shuttingDown, let current = await store.session(session.id), current.status != .archived,
              current.agents.first(where: { $0.id == agentID })?.mode == .terminal else { return }
        let terminal = current.terminals.first { $0.id == terminalID }
        if let terminal {
            guard terminal.state != .running else { return }
        } else if current.terminals.contains(where: { $0.agentID == agentID }) {
            return
        }
        await endHandoff(agentID, terminal: terminal, in: current.id)
    }

    /// Before terminals are restored (`Daemon.start`): mirrors each hand-off whose TUI is about to be relaunched, so nothing
    /// it writes once it runs again is missed.
    public func prepareHandoffs() async {
        for session in await store.snapshot.sessions where session.status != .archived {
            guard let project = await store.project(session.projectID) else { continue }
            for agent in session.agents where agent.mode == .terminal {
                guard session.terminals.contains(where: { $0.agentID == agent.id && $0.state == .running }) else { continue }
                await agents.startMirroring(agent.id, in: session, project: project)
            }
        }
    }

    /// After terminals are restored (`Daemon.start`): a hand-off whose TUI came back is mirrored (if `prepareHandoffs`
    /// didn't already); one whose terminal didn't (it exited, or couldn't be relaunched) is over.
    public func resumeHandoffs() async {
        for session in await store.snapshot.sessions where session.status != .archived && session.agents.contains(where: { $0.mode == .terminal }) {
            await waitForOperation(on: session.id)
            defer { endOperation(on: session.id) }
            guard let current = await store.session(session.id), current.status != .archived,
                  let project = await store.project(current.projectID) else { continue }
            for agent in current.agents where agent.mode == .terminal {
                let terminal = current.terminals.first { $0.agentID == agent.id }
                if let terminal, terminal.state == .running {
                    if await !agents.isMirroring(agent.id) {
                        await agents.startMirroring(agent.id, in: current, project: project)
                    }
                } else {
                    await endHandoff(agent.id, terminal: terminal, in: current.id)
                }
            }
        }
    }

    /// Every hand-off ends here, under the session's guard: the TUI is killed and its terminal removed (so the transcript
    /// stops changing), then the mirror stops after a last read, a transcript the TUI started (`/clear`, a fork) is adopted,
    /// and the agent is rendered again. A TUI that couldn't start is recorded as the agent's last exit, so the rendered view
    /// says why the hand-off ended.
    private func endHandoff(_ agentID: AgentID, terminal: TerminalInfo?, in sessionID: SessionID) async {
        guard !shuttingDown else { return }
        // Read before the close forgets it.
        let notRestored: String? = if let terminal { await terminals.notRestoredReason(of: terminal.id) } else { nil }
        if let terminal {
            do {
                try await terminals.close(terminal.id)
            } catch {
                Self.logger.error("Couldn't close hand-off terminal \(terminal.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        // Stopped before the conversation can be discarded below: a live tail would publish into a fresh, unseeded channel.
        await agents.stopMirroring(agentID)
        guard let session = await store.session(sessionID), let project = await store.project(session.projectID),
              let agent = session.agents.first(where: { $0.id == agentID }) else { return }
        // Without its terminal there is no knowing when the TUI started, so nothing is adopted.
        let newer: String? = if let since = terminal?.createdAt {
            await agents.newerConversationID(for: agent, in: session, project: project, since: since)
        } else {
            nil
        }
        // A restore that refused to relaunch says why (a removed account, a missing claude…); a bare 127 from the
        // terminal itself most likely means the binary couldn't be run.
        let failure: AgentExit? = if let notRestored {
            AgentExit(reason: .launchFailed, message: "Claude couldn't be restarted in its terminal: \(notRestored)", at: now())
        } else if terminal?.exitCode == 127 {
            AgentExit(reason: .launchFailed, message: await exit127Message(for: agent, in: session, project: project), at: now())
        } else {
            nil
        }
        do {
            try await store.updateSession(sessionID) { session in
                guard let index = session.agents.firstIndex(where: { $0.id == agentID }) else { return }
                session.agents[index].mode = .rendered
                if let failure {
                    session.agents[index].lastExit = failure
                    if session.status != .missing, session.status != .archived { session.status = AgentSupervisor.status(of: session.agents) }
                }
                if let newer, session.agents[index].conversationID != newer {
                    if let current = session.agents[index].conversationID { session.agents[index].previousConversationIDs.append(current) }
                    session.agents[index].conversationID = newer
                }
            }
        } catch {
            Self.logger.error("Couldn't save the end of \(agentID, privacy: .public)'s hand-off: \(error.localizedDescription, privacy: .public)")
            return
        }
        if newer != nil {
            await agents.discardConversation(agentID)
            await agents.seedFromAdoptedTranscript(agentID, in: sessionID)
        }
        // A pick made during the hand-off was only stored: `effective` now follows what the next launch will use. With
        // nothing recorded about before, nothing counts as changed, so what Claude (or the transcript) reported is kept.
        let config = await configs.config(for: project)
        let resolved = await agents.resolvedSettings(for: agent, config: config)
        await agents.scheduleReconcile(agent: agentID, session: sessionID, previous: resolved).value
    }

    /// A bare 127 means the program couldn't be run: `claude.binaryPath` is the suspect only when claude no longer resolves.
    private func exit127Message(for agent: Agent, in session: Session, project: Project) async -> String {
        let base = "Claude couldn't be started in its terminal (exit status 127)"
        if await agents.providerResolves(for: agent, in: session, project: project) {
            return base + "; check the working directory and the account's environment."
        }
        return base + "; check claude.binaryPath."
    }

    private func setMode(_ mode: AgentMode, of agentID: AgentID, in sessionID: SessionID) async throws -> Session {
        do {
            // Durable: the hand-off's callers undo it (release the grant, end the TUI) when this throws (#646).
            return try await store.updateSession(sessionID, durable: true) { session in
                guard let index = session.agents.firstIndex(where: { $0.id == agentID }) else { return }
                session.agents[index].mode = mode
            }
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't save the hand-off: \(error.localizedDescription)")
        }
    }

    /// Surfaces git failures (and launch failures such as a missing working directory) as the protocol's `gitFailed` domain error.
    func mappingGitErrors<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let error as GitError {
            throw ProtocolError(code: .gitFailed, message: error.description)
        } catch let error as CocoaError {
            // git couldn't even be launched (e.g. the repository directory is gone).
            throw ProtocolError(code: .gitFailed, message: error.localizedDescription)
        }
    }

    /// Brings stored status in line with reality after a (re)start: turns that were in flight are marked interrupted,
    /// and worktrees may have been deleted or restored outside Percolator.
    public func reconcile() async throws {
        let timestamp = now()
        // An archived session is never renamed again: a name still pending there is cleared too.
        for session in await store.snapshot.sessions where session.status == .archived && session.namePending != nil {
            try await store.updateSession(session.id) { $0.namePending = nil }
        }
        interruptedAtStart = []
        for session in await store.snapshot.sessions where session.status != .archived {
            // Same rule as below, from the copy read now (the continuation, #494, re-checks everything it needs).
            let inTurnNow = session.agents.filter { $0.turn != nil }
            let wasActive = session.status == .running || session.status == .waiting
            let cut = !inTurnNow.isEmpty ? inTurnNow : wasActive ? session.agents.filter { $0.conversationID != nil } : []
            interruptedAtStart += cut.map { InterruptedTurn(agentID: $0.id, sessionID: session.id, pendingRequest: $0.pendingRequest != nil) }
            var worktreeExists: Bool?
            if case let .worktree(path, _, _, _) = session.workspace {
                worktreeExists = FileManager.default.fileExists(atPath: path)
            }
            // A create the previous daemon died in (#667): it never was a session, and its checkout may be partial. No
            // one worked in it (create held its guard), so the worktree goes, and a branch git made for it: once the
            // folder exists, `git worktree add -b` got past making the branch, so it is Percolator's. With no folder the
            // branch is left alone: it may be the person's (a typed name git never got to refuse).
            if session.status == .creating, case let .worktree(path, branch, baseRef, true) = session.workspace {
                if worktreeExists == true, let project = await store.project(session.projectID) {
                    await removeOrphanedWorktree(
                        repository: URL(fileURLWithPath: project.path, isDirectory: true),
                        path: URL(fileURLWithPath: path, isDirectory: true), branch: baseRef == nil ? nil : branch
                    )
                }
                try await store.removeSession(session.id)
                continue
            }
            try await store.updateSession(session.id) { [worktreeExists] session in
                // Re-check against the stored copy: it may have been archived since the snapshot.
                guard session.status != .archived else { return }
                // A name the previous daemon was still generating is lost with it: the placeholder stays.
                session.namePending = nil
                // Read before the worktree check below can change the status: a turn that died with the previous daemon
                // is interrupted whether or not the worktree survived.
                let statusWasActive = session.status == .running || session.status == .waiting
                let inTurn = session.agents.indices.filter { session.agents[$0].turn != nil }
                if worktreeExists == false {
                    session.status = .missing
                } else if worktreeExists == true, session.status == .missing {
                    session.status = .idle
                }
                if statusWasActive || !inTurn.isEmpty {
                    // Claude's transcript keeps what the turn had produced.
                    if session.status != .missing { session.status = .stopped }
                    // Only agents that were mid-turn. A state file from before per-agent turns has none marked: then
                    // every agent that ever ran is treated as interrupted, as it always was.
                    let interrupted = !inTurn.isEmpty ? inTurn : session.agents.indices.filter { session.agents[$0].conversationID != nil }
                    for index in interrupted {
                        session.agents[index].turn = nil
                        session.agents[index].turnStartedAt = nil
                        session.agents[index].pendingRequest = nil
                        session.agents[index].lastExit = AgentExit(
                            reason: .daemonRestart, message: "percolatord stopped during this turn", at: timestamp
                        )
                    }
                } else if session.status == .creating {
                    session.status = .idle
                }
            }
        }
    }
}
