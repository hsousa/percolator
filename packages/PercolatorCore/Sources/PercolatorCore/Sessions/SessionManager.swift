import Foundation
import os
import PercolatorProtocol

/// Owns project registration and the session lifecycle (create, archive, reconcile).
public actor SessionManager {
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "sessions")

    let store: StateStore
    private let worktrees: WorktreeService
    private let configs: ProjectConfigs
    let agents: AgentSupervisor
    private let terminals: TerminalSupervisor
    private let accounts: AccountStore
    private let paths: PercolatorPaths
    private let hostID: HostID
    private let now: @Sendable () -> Date
    private var busySessions: Set<SessionID> = []
    private(set) var shuttingDown = false
    /// Agents whose Send now interrupted their turn, with the prompt it was for: that turn's end starts it whatever its
    /// outcome if still queued (`SessionManager+Queue`). Cleared by any dispatch and by the turn settling.
    var sendNowArmed: [AgentID: String] = [:]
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

    init(
        store: StateStore,
        worktrees: WorktreeService,
        configLoader: ConfigLoader,
        agents: AgentSupervisor,
        terminals: TerminalSupervisor,
        accounts: AccountStore,
        paths: PercolatorPaths,
        hostID: HostID,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.worktrees = worktrees
        self.configs = ProjectConfigs(loader: configLoader, worktrees: worktrees)
        self.agents = agents
        self.terminals = terminals
        self.accounts = accounts
        self.paths = paths
        self.hostID = hostID
        self.now = now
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
        let caseInsensitive = root.isOnCaseInsensitiveVolume
        let key = await store.projects.first { URL.pathsMatch($0.path, root.path, caseInsensitive: caseInsensitive) }?.path ?? root.path
        return try await store.addProject(at: key) { [hostID] in
            Project(id: ProjectID(host: hostID), name: root.lastPathComponent, path: root.path, isGitRepository: isGit)
        }
    }

    /// Sets the host-wide project grouping; every client follows the `projects.order` event it publishes.
    public func setProjectGrouping(_ grouping: ProjectGrouping) async throws -> ProjectGrouping {
        try await store.setProjectGrouping(grouping)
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
        if let hash = params.hash {
            let status = await configs.trustStatus(for: project)
            guard status.hash == hash else {
                throw ProtocolError(code: .invalidRequest, message: "\(project.name)'s commands changed since they were shown; review them again")
            }
        }
        let hash = params.hash
        do {
            return try await store.updateProject(project.id) { $0.trustedConfigHash = hash }
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't save the project's trust: \(error.localizedDescription)")
        }
    }

    // MARK: Tint

    /// Sets the project's own tint (`#RRGGBB`), or with nil clears it back to the default.
    public func setProjectTint(_ params: SetTintParams) async throws -> Project {
        guard await store.project(params.projectID) != nil else {
            throw ProtocolError(code: .notFound, message: "No such project \(params.projectID)")
        }
        let tint: String?
        if let raw = params.tint {
            guard let normalized = TintHex.normalized(raw) else {
                throw ProtocolError(code: .invalidTint, message: "A tint is #RRGGBB, not \(raw)")
            }
            tint = normalized
        } else {
            tint = nil
        }
        do {
            return try await store.updateProject(params.projectID) { $0.tint = tint }
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't save the project's tint: \(error.localizedDescription)")
        }
    }

    // MARK: Accounts

    /// The pin to store for a requested account: nil for none or the default account (the person's own login), the id
    /// for a registered account, and `accountUnavailable` for anything else (a pin never falls back to the default).
    private func validatedAccount(_ id: AccountID?) async throws -> AccountID? {
        guard let id, id != Account.defaultID else { return nil }
        guard await accounts.account(id) != nil else {
            throw ProtocolError(code: .accountUnavailable, message: "Account \(id) doesn't exist.")
        }
        return id
    }

    /// After `id` has been removed from the registry: projects defaulting to it fall back to Default, and the agents of
    /// non-archived sessions pinned to it are stopped, since their processes run under the removed login. Stopping is what
    /// archive does to idle agents (the process goes, a turn in flight ends interrupted); nothing is archived and the pins
    /// stay, dangling, so prompts fail with `accountUnavailable` until the session is re-pinned. Hand-off terminals (the
    /// person's own `claude --resume` TUI) are left alone: closing one would end their terminal under them.
    func releaseAccount(_ id: AccountID) async {
        for project in await store.snapshot.projects where project.defaultAccountID == id {
            do {
                _ = try await store.updateProject(project.id) { if $0.defaultAccountID == id { $0.defaultAccountID = nil } }
            } catch {
                Self.logger.error("Couldn't clear the default account of \(project.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        let pinned = await store.snapshot.sessions.filter { $0.status != .archived && $0.accountID == id }
        await agents.stop(pinned.flatMap { $0.agents.map(\.id) })
    }

    /// Sets the account new sessions in the project pin unless they ask for another; nil or `default` clears it.
    public func setProjectDefaultAccount(_ params: SetProjectAccountParams) async throws -> Project {
        guard await store.project(params.projectID) != nil else {
            throw ProtocolError(code: .notFound, message: "No such project \(params.projectID)")
        }
        let account = try await validatedAccount(params.accountID)
        do {
            return try await store.updateProject(params.projectID) { $0.defaultAccountID = account }
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't save the project's account: \(error.localizedDescription)")
        }
    }

    /// Re-pins the session. Only until its first prompt: once any agent has a Claude conversation, that conversation
    /// belongs to the account's login, so the pin is locked. Takes the session's operation guard, so it can't slip in
    /// between a first prompt reading the pin and recording its conversation.
    public func setSessionAccount(_ params: SetAccountParams) async throws -> Session {
        guard await store.session(params.sessionID) != nil else {
            throw ProtocolError(code: .notFound, message: "No such session \(params.sessionID)")
        }
        let account = try await validatedAccount(params.accountID)
        try await beginOperation(on: params.sessionID)
        defer { endOperation(on: params.sessionID) }
        guard let current = await store.session(params.sessionID) else {
            throw ProtocolError(code: .notFound, message: "No such session \(params.sessionID)")
        }
        guard current.status != .archived else {
            throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived")
        }
        guard !current.agents.contains(where: { $0.claudeSessionID != nil }) else {
            throw ProtocolError(code: .accountLocked, message: "\(current.name) already has a conversation; its account can't change.")
        }
        let updated: Session
        do {
            // A limit is the old account's: the new pin starts with none (and no reset timer, below).
            updated = try await store.updateSession(current.id) { session in
                session.accountID = account
                for index in session.agents.indices { session.agents[index].limit = nil }
            }
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't save the session's account: \(error.localizedDescription)")
        }
        await agents.dropLimitTimers(of: updated.agents.map(\.id), in: updated.id)
        return updated
    }

    // MARK: Agent settings

    /// Replaces the agent's own model/effort/mode (all nil clears them). Stored and published first, under the session's
    /// operation guard (waited for, never refused as busy); then, outside it, the agent is reconciled (queued behind any
    /// reconcile still in flight for it): a running Claude gets the fields whose resolved value changed since its launch.
    /// In terminal mode nothing is sent: the next TUI launch and the return to the rendered view use the resolved flags.
    /// Answers the agent once the change has been applied.
    public func setAgentSettings(_ params: SetAgentSettingsParams) async throws -> Agent {
        if let reason = params.settings.validationError() {
            throw ProtocolError(code: .invalidRequest, message: "Invalid agent settings: \(reason)")
        }
        guard let session = await store.session(containingAgent: params.agentID) else {
            throw ProtocolError(code: .notFound, message: "No such agent \(params.agentID)")
        }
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
            previous = AgentSettings.resolved(agent: agent.settings, project: project.agentDefaults, config: config)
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

    /// Replaces the project's default model/effort/mode (all nil clears them; the person's choice, stored by the daemon and
    /// not trust-gated). Every non-archived, rendered agent of the project is then reconciled with what is stored (its own
    /// pick leaves the field to the project), as `setAgentSettings` does; each reconcile reads the agent and the project
    /// when it runs, so a racing pick, launch or other default change can't make it apply a stale value. Answers the
    /// project once the changes have been applied.
    public func setProjectAgentDefaults(_ params: SetProjectAgentDefaultsParams) async throws -> Project {
        if let reason = params.settings.validationError() {
            throw ProtocolError(code: .invalidRequest, message: "Invalid agent settings: \(reason)")
        }
        guard let before = await store.project(params.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such project \(params.projectID)")
        }
        let defaults = params.settings.isEmpty ? nil : params.settings
        // Read before the write, so each agent's fallback `previous` comes from the same pre-write state as `before`.
        let sessions = await store.sessions(in: params.projectID)
        let project: Project
        do {
            project = try await store.updateProject(params.projectID) { $0.agentDefaults = defaults }
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't save the project's agent defaults: \(error.localizedDescription)")
        }
        let config = await configs.config(for: project)
        var pending: [Task<Void, Never>] = []
        for session in sessions where session.status != .archived {
            for agent in session.agents where agent.mode == .rendered {
                // Only consulted when nothing records what the agent last resolved to (after a restart).
                let previous = AgentSettings.resolved(agent: agent.settings, project: before.agentDefaults, config: config)
                pending.append(await agents.scheduleReconcile(agent: agent.id, session: session.id, previous: previous))
            }
        }
        for task in pending { await task.value }
        return project
    }

    // MARK: Sessions

    /// What `createSession` would make for the same parameters, without making it: no worktree, no state change.
    /// Shares `planWorkspace` with `createSession`, so the two cannot drift. An empty name previews as the empty slug's
    /// placeholder (`Slug.make`). Advisory only: a concurrent create can take the name, and create re-runs the collision check.
    public func previewWorkspace(_ params: SessionPreviewParams) async throws -> WorkspacePreview {
        guard let project = await store.project(params.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such project \(params.projectID)")
        }
        let name = params.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let config = await configs.config(for: project)
        switch try await planWorkspace(project: project, name: name, request: params.workspace, config: config) {
        case .root:
            return WorkspacePreview(kind: .root)
        case let .newWorktree(directory, branch, _):
            return WorkspacePreview(kind: .worktree, branch: branch, directoryName: directory.lastPathComponent)
        case let .existingWorktree(path, branch):
            return WorkspacePreview(kind: .worktree, branch: branch, directoryName: URL(fileURLWithPath: path).lastPathComponent)
        }
    }

    /// Where a new session's workspace will be, decided but not made.
    private enum WorkspacePlan {
        case root
        case newWorktree(directory: URL, branch: String, baseRef: String)
        case existingWorktree(path: String, branch: String?)
    }

    /// The default (`useRoot` / `request`) and the worktree branch/directory selection (slug, collision suffix,
    /// explicit branch), shared by `createSession` and `previewWorkspace`. Creates nothing.
    private func planWorkspace(project: Project, name: String, request: WorkspaceRequest?, config: ResolvedConfig) async throws -> WorkspacePlan {
        let projectURL = URL(fileURLWithPath: project.path, isDirectory: true)
        let useRoot = config.defaultWorkspace == .root || !project.isGitRepository
        switch request ?? (useRoot ? .root : .newWorktree(branch: nil, baseRef: nil)) {
        case .root:
            return .root

        case let .newWorktree(branch, baseRef):
            guard project.isGitRepository else {
                throw ProtocolError(code: .invalidRequest, message: "\(project.name) is not a git repository")
            }
            let slug = Slug.make(name)
            let base = baseRef ?? config.baseRef
            let worktreeRoot = config.worktreeDirectory(projectName: project.name, paths: paths)
            let branchName: String
            let directory: URL
            if let branch {
                if let violation = BranchNameRules.violation(branch) {
                    throw ProtocolError(code: .invalidBranchName, message: "Invalid branch name \"\(branch)\": \(violation)")
                }
                branchName = branch
                directory = worktreeRoot.appending(path: slug, directoryHint: .isDirectory)
                guard !FileManager.default.fileExists(atPath: directory.path) else {
                    throw ProtocolError(code: .invalidRequest, message: "Worktree path already exists: \(directory.path)")
                }
            } else {
                // Same-named (or all-non-ASCII, so all-"session") sessions share a slug: the first suffix that frees
                // both the directory and the derived branch is used for both, so they stay matched.
                var suffix = 1
                while true {
                    let candidate = suffix == 1 ? slug : "\(slug)-\(suffix)"
                    let candidateDirectory = worktreeRoot.appending(path: candidate, directoryHint: .isDirectory)
                    let candidateBranch = config.branchPrefix + candidate
                    // A branch name git can't check is left to validateBranchName below, which reports it.
                    let branchTaken = try? await worktrees.branchExists(repository: projectURL, branch: candidateBranch)
                    if !FileManager.default.fileExists(atPath: candidateDirectory.path), branchTaken != true {
                        directory = candidateDirectory
                        branchName = candidateBranch
                        break
                    }
                    suffix += 1
                }
            }
            do {
                try await worktrees.validateBranchName(branchName, repository: projectURL)
            } catch let error as GitError where WorktreeService.isInvalidNameVerdict(error) {
                let reason = error.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                throw ProtocolError(
                    code: .invalidBranchName, message: "Invalid branch name \"\(branchName)\"" + (reason.isEmpty ? "" : " (\(reason))")
                )
            } catch let error as GitError {
                // git itself failed (not a repository, ...): not a verdict on the name.
                throw ProtocolError(code: .gitFailed, message: error.description)
            } catch let error as CocoaError {
                throw ProtocolError(code: .gitFailed, message: error.localizedDescription)
            }
            return .newWorktree(directory: directory, branch: branchName, baseRef: base)

        case let .existingWorktree(path):
            guard project.isGitRepository else {
                throw ProtocolError(code: .invalidRequest, message: "\(project.name) is not a git repository")
            }
            let target = URL(fileURLWithPath: path, isDirectory: true).canonicalized.path
            let match = try await mappingGitErrors { try await worktrees.list(repository: projectURL) }.first {
                URL(fileURLWithPath: $0.path, isDirectory: true).canonicalized.path == target
            }
            guard let match else {
                throw ProtocolError(code: .notFound, message: "No worktree of \(project.name) at \(path)")
            }
            return .existingWorktree(path: target, branch: match.branch)
        }
    }

    public func createSession(_ params: SessionCreateParams) async throws -> Session {
        guard let project = await store.project(params.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such project \(params.projectID)")
        }
        let name = params.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            throw ProtocolError(code: .invalidRequest, message: "Session name is empty")
        }
        // Before any worktree exists: a refused pin leaves nothing behind.
        let accountID = try await validatedAccount(params.accountID ?? project.defaultAccountID)
        let projectURL = URL(fileURLWithPath: project.path, isDirectory: true)
        let config = await configs.config(for: project)

        let workspace: Workspace
        switch try await planWorkspace(project: project, name: name, request: params.workspace, config: config) {
        case .root:
            workspace = .root
        case let .newWorktree(directory, branchName, base):
            try await mappingGitErrors {
                try await worktrees.add(repository: projectURL, path: directory, branch: branchName, baseRef: base)
            }
            workspace = .worktree(path: directory.canonicalized.path, branch: branchName, baseRef: base, owned: true)
        case let .existingWorktree(path, branch):
            workspace = .worktree(path: path, branch: branch, baseRef: nil, owned: false)
        }

        let timestamp = now()
        let session = Session(
            id: SessionID(host: hostID),
            projectID: project.id,
            name: name,
            workspace: workspace,
            status: .idle,
            agents: [Agent(id: AgentID(host: hostID), claudeSessionID: nil, previousClaudeSessionIDs: [])],
            createdAt: timestamp,
            lastActivityAt: timestamp,
            accountID: accountID
        )
        do {
            try await store.insert(session)
        } catch {
            // Don't leave a worktree and branch behind that no session knows about.
            if case let .worktree(path, branch?, _, true) = workspace {
                await removeOrphanedWorktree(repository: projectURL, path: URL(fileURLWithPath: path, isDirectory: true), branch: branch)
            }
            throw error
        }
        return session
    }

    /// Best effort: the caller is already failing, and a leftover worktree is no worse than before.
    private func removeOrphanedWorktree(repository: URL, path: URL, branch: String) async {
        try? await worktrees.remove(repository: repository, path: path, force: true)
        try? await worktrees.prune(repository: repository)
        try? await worktrees.deleteBranch(repository: repository, branch: branch, force: true)
    }

    /// Claims `id` for one operation; a concurrent one gets `sessionBusy`. Pair with `endOperation(on:)` in a `defer`.
    func beginOperation(on id: SessionID) async throws {
        guard !busySessions.contains(id), openingTerminals[id] == nil else { throw await busyError(id) }
        busySessions.insert(id)
    }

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

    /// A client is showing the session: clears its unread flag. Idempotent (no change publishes nothing). An archived
    /// session is returned untouched: archiving cleared its flag already, and nothing writes to it any more.
    public func markSeen(_ target: SessionTarget) async throws -> Session {
        guard let current = await store.session(target.sessionID) else {
            throw ProtocolError(code: .notFound, message: "No such session \(target.sessionID)")
        }
        if current.status == .archived { return current }
        do {
            // Checked again inside the store: an archive may have committed since the read above.
            return try await store.updateSession(target.sessionID) { if $0.status != .archived { $0.unread = false } }
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't save the session: \(error.localizedDescription)")
        }
    }

    public func archiveSession(_ params: SessionArchiveParams) async throws -> Session {
        guard let session = await store.session(params.sessionID),
              let project = await store.project(session.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such session \(params.sessionID)")
        }
        try await beginOperation(on: session.id)
        defer { endOperation(on: session.id) }
        // Already archived: nothing to do, and no git checks that could fail on a gone worktree.
        if let current = await store.session(session.id), current.status == .archived { return current }
        let agentIDs = session.agents.map(\.id)
        // A working agent is never killed by a plain archive; `force` is the explicit way to discard its turn.
        if !params.force, await agents.isBusy(agentIDs) {
            throw ProtocolError(code: .sessionBusy, message: "\(session.name)'s agent is working; interrupt it first or force-archive.")
        }
        if params.removeWorktree, case let .worktree(path, branch?, _, owned) = session.workspace, owned {
            let repository = URL(fileURLWithPath: project.path, isDirectory: true)
            let worktree = URL(fileURLWithPath: path, isDirectory: true)
            // Another live session working in this worktree (it adopted it) would lose its workspace; not even `force` overrides that.
            let target = worktree.canonicalized.path
            let sharing = await store.snapshot.sessions.first { other in
                guard other.id != session.id, other.projectID == session.projectID, other.status != .archived,
                      case let .worktree(otherPath, _, _, _) = other.workspace else { return false }
                return URL(fileURLWithPath: otherPath, isDirectory: true).canonicalized.path == target
            }
            if let sharing {
                throw ProtocolError(
                    code: .invalidRequest,
                    message: "\(sharing.name) is also working in \(session.name)'s worktree; archive it first or keep the worktree."
                )
            }
            try await mappingGitErrors {
                // A branch deleted outside Percolator is already gone: nothing to check as merged, nothing to delete.
                let branchExists = try await worktrees.branchExists(repository: repository, branch: branch)
                // Read-only refusals first, with the agents untouched: a refused archive must not kill anything,
                // and a failure must not leave the worktree removed but the session un-archived.
                if !params.force {
                    if branchExists, try await worktrees.isBranchMerged(repository: repository, branch: branch) == false {
                        throw ProtocolError(code: .workspaceDirty, message: "\(session.name)'s branch \(branch) has unmerged commits")
                    }
                    if FileManager.default.fileExists(atPath: path), try await worktrees.hasUncommittedChanges(worktree) {
                        throw ProtocolError(code: .workspaceDirty, message: "\(session.name) has uncommitted changes")
                    }
                }
                // Nothing may keep editing the workspace while it is removed. Idle agents lose nothing here. The terminals'
                // processes are killed but stay listed (as exited, scrollback kept) until the archive commits below.
                await agents.stop(agentIDs)
                await haltTerminals(of: session.id)
                await afterStop?()
                if FileManager.default.fileExists(atPath: path) {
                    // An idle Claude's background shell may have written since the check above. If so the agents are
                    // already stopped (acceptable: they resume on the next prompt) and the terminal shells are dead
                    // (their running commands are lost, their scrollback and listing are kept), but nothing has been removed.
                    if !params.force, try await worktrees.hasUncommittedChanges(worktree) {
                        throw ProtocolError(code: .workspaceDirty, message: "\(session.name) has uncommitted changes")
                    }
                    try await worktrees.remove(repository: repository, path: worktree, force: params.force)
                }
                try await worktrees.prune(repository: repository)
                if branchExists {
                    try await worktrees.deleteBranch(repository: repository, branch: branch, force: params.force)
                }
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
            // A hand-off ends with the archive: its terminal goes below and `forget` stops its mirror.
            // Its tasks ended with its agents, and the archived session is never updated again to say so.
            for index in $0.agents.indices {
                $0.agents[index].mode = .rendered
                $0.agents[index].runningTasks = nil
            }
        }
        // Only now that the archive is committed do the terminals go: a refusal or failure above leaves them listed.
        await stopTerminals(of: session.id)
        // Only once committed: a refused or failed archive keeps the agents' conversations and runners.
        await agents.forget(agentIDs)
        return try await store.updateSession(archived.id) { _ in }
    }

    /// Kills the session's terminal processes but keeps them listed (exited), so a refused archive loses no more than the
    /// running shells. Same guard reasoning as `stopTerminals`.
    private func haltTerminals(of id: SessionID) async {
        guard let current = await store.session(id) else { return }
        await terminals.halt(current.terminals.map(\.id))
    }

    /// Kills the session's terminals (running or not). Reads the list now, under the operation guard: `open` takes the same
    /// guard, so nothing can be added between this read and the archive, and the caller's earlier copy may be stale.
    private func stopTerminals(of id: SessionID) async {
        guard let current = await store.session(id) else { return }
        await terminals.stop(current.terminals.map(\.id))
    }

    func setAfterStopForTesting(_ hook: (@Sendable () async -> Void)?) { afterStop = hook }

    /// Starts a turn on `params.agentID`, or queues the prompt while a turn runs or others are queued (`deliver`). Returns once
    /// Claude has the prompt, or once it is queued; progress arrives as events.
    public func prompt(_ params: AgentPromptParams) async throws {
        guard !params.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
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
        try await deliver(params.text, agent: params.agentID, in: current, project: project)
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
        if await agents.isBusy([agent.id]), !params.interrupt {
            throw ProtocolError(code: .turnActive, message: "\(current.name)'s agent is working; handing off ends its turn.")
        }
        // The structured process stops here (a running turn ends, leaving the session idle); the TUI continues from what
        // Claude saved. Prompts are refused from the mode change on, and the operation guard holds them off until then.
        await agents.stop([agent.id])
        // Handed off on disk before the TUI exists: a crash from here on leaves a hand-off whose terminal is missing (the next
        // start ends it), never a restored TUI next to an agent that takes prompts.
        let handedOff = try await setMode(.terminal, of: agent.id, in: current.id)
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
            await agents.newerTranscriptID(for: agent, in: session, project: project, since: since)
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
                if let newer, session.agents[index].claudeSessionID != newer {
                    if let current = session.agents[index].claudeSessionID { session.agents[index].previousClaudeSessionIDs.append(current) }
                    session.agents[index].claudeSessionID = newer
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
        let resolved = AgentSettings.resolved(agent: agent.settings, project: project.agentDefaults, config: config)
        await agents.scheduleReconcile(agent: agentID, session: sessionID, previous: resolved).value
    }

    /// A bare 127 means the program couldn't be run: `claude.binaryPath` is the suspect only when claude no longer resolves.
    private func exit127Message(for agent: Agent, in session: Session, project: Project) async -> String {
        let base = "Claude couldn't be started in its terminal (exit status 127)"
        if await agents.claudeResolves(for: session, project: project) {
            return base + "; check the working directory and the account's environment."
        }
        return base + "; check claude.binaryPath."
    }

    private func setMode(_ mode: AgentMode, of agentID: AgentID, in sessionID: SessionID) async throws -> Session {
        do {
            return try await store.updateSession(sessionID) { session in
                guard let index = session.agents.firstIndex(where: { $0.id == agentID }) else { return }
                session.agents[index].mode = mode
            }
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't save the hand-off: \(error.localizedDescription)")
        }
    }

    /// Surfaces git failures (and launch failures such as a missing working directory) as the protocol's `gitFailed` domain error.
    private func mappingGitErrors<T>(_ body: () async throws -> T) async throws -> T {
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
        for session in await store.snapshot.sessions where session.status != .archived {
            var worktreeExists: Bool?
            if case let .worktree(path, _, _, _) = session.workspace {
                worktreeExists = FileManager.default.fileExists(atPath: path)
            }
            try await store.updateSession(session.id) { [worktreeExists] session in
                // Re-check against the stored copy: it may have been archived since the snapshot.
                guard session.status != .archived else { return }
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
                    let interrupted = !inTurn.isEmpty ? inTurn : session.agents.indices.filter { session.agents[$0].claudeSessionID != nil }
                    for index in interrupted {
                        session.agents[index].turn = nil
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
