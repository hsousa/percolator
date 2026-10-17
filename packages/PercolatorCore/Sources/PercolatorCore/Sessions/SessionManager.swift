import Foundation
import PercolatorProtocol

/// Owns project registration and the session lifecycle (create, archive, reconcile).
public actor SessionManager {
    private let store: StateStore
    private let worktrees: WorktreeService
    private let configs: ProjectConfigs
    private let agents: AgentSupervisor
    private let terminals: TerminalSupervisor
    private let paths: PercolatorPaths
    private let hostID: HostID
    private let now: @Sendable () -> Date
    private var busySessions: Set<SessionID> = []
    /// Sessions with terminal opens/restarts in flight. These share the session (any number at once) but exclude the
    /// exclusive operations (prompt, archive), which in turn exclude them.
    private var openingTerminals: [SessionID: Int] = [:]
    /// Test seam: runs after archive stopped the agents and halted the terminals, before the final dirty recheck.
    private var afterStop: (@Sendable () async -> Void)?

    init(
        store: StateStore,
        worktrees: WorktreeService,
        configLoader: ConfigLoader,
        agents: AgentSupervisor,
        terminals: TerminalSupervisor,
        paths: PercolatorPaths,
        hostID: HostID,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.worktrees = worktrees
        self.configs = ProjectConfigs(loader: configLoader, worktrees: worktrees)
        self.agents = agents
        self.terminals = terminals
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
        return try await store.addProject(at: root.path) { [hostID] in
            Project(id: ProjectID(host: hostID), name: root.lastPathComponent, path: root.path, isGitRepository: isGit)
        }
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

    // MARK: Sessions

    public func createSession(_ params: SessionCreateParams) async throws -> Session {
        guard let project = await store.project(params.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such project \(params.projectID)")
        }
        let name = params.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            throw ProtocolError(code: .invalidRequest, message: "Session name is empty")
        }
        let projectURL = URL(fileURLWithPath: project.path, isDirectory: true)
        let config = await configs.config(for: project)
        let useRoot = config.defaultWorkspace == .root || !project.isGitRepository
        let request = params.workspace ?? (useRoot ? .root : .newWorktree(branch: nil, baseRef: nil))

        let workspace: Workspace
        switch request {
        case .root:
            workspace = .root

        case let .newWorktree(branch, baseRef):
            guard project.isGitRepository else {
                throw ProtocolError(code: .invalidRequest, message: "\(project.name) is not a git repository")
            }
            let slug = Slug.make(name)
            let branchName = branch ?? config.branchPrefix + slug
            let base = baseRef ?? config.baseRef
            let directory = config.worktreeDirectory(projectName: project.name, paths: paths)
                .appending(path: slug, directoryHint: .isDirectory)
            guard !FileManager.default.fileExists(atPath: directory.path) else {
                throw ProtocolError(code: .invalidRequest, message: "Worktree path already exists: \(directory.path)")
            }
            do {
                try await worktrees.validateBranchName(branchName, repository: projectURL)
            } catch is GitError {
                throw ProtocolError(code: .invalidRequest, message: "Invalid branch name: \(branchName)")
            }
            try await mappingGitErrors {
                try await worktrees.add(repository: projectURL, path: directory, branch: branchName, baseRef: base)
            }
            workspace = .worktree(path: directory.canonicalized.path, branch: branchName, baseRef: base, owned: true)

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
            workspace = .worktree(path: target, branch: match.branch, baseRef: nil, owned: false)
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
            lastActivityAt: timestamp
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
    }

    /// Shared claim for terminal opens and restarts: refused only while an exclusive operation holds the session, so an app
    /// restoring its layout can open several terminals at once. Pair with `endTerminalWork(on:)` in a `defer`.
    private func beginTerminalWork(on id: SessionID) async throws {
        guard !busySessions.contains(id) else { throw await busyError(id) }
        openingTerminals[id, default: 0] += 1
    }

    private func endTerminalWork(on id: SessionID) {
        guard let count = openingTerminals[id] else { return }
        openingTerminals[id] = count > 1 ? count - 1 : nil
    }

    private func busyError(_ id: SessionID) async -> ProtocolError {
        let name = await store.session(id)?.name ?? "\(id)"
        return ProtocolError(code: .sessionBusy, message: "\(name) is busy with another operation")
    }

    public func applyLayout(_ params: LayoutApplyParams) async throws -> Session {
        guard await store.session(params.sessionID) != nil else {
            throw ProtocolError(code: .notFound, message: "No such session \(params.sessionID)")
        }
        return try await store.applyLayout(params.op, to: params.sessionID)
    }

    /// A client is showing the session: clears its unread flag. Idempotent (no change publishes nothing).
    public func markSeen(_ target: SessionTarget) async throws -> Session {
        guard await store.session(target.sessionID) != nil else {
            throw ProtocolError(code: .notFound, message: "No such session \(target.sessionID)")
        }
        do {
            return try await store.updateSession(target.sessionID) { $0.unread = false }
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

    /// Starts a turn on `params.agentID`. Returns once Claude has the prompt; progress arrives as events.
    public func prompt(_ params: AgentPromptParams) async throws {
        guard !params.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ProtocolError(code: .invalidRequest, message: "The prompt is empty")
        }
        guard let session = await store.session(containingAgent: params.agentID) else {
            throw ProtocolError(code: .notFound, message: "No such agent \(params.agentID)")
        }
        try await beginOperation(on: session.id)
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
        try await agents.startTurn(params.text, agent: params.agentID, in: current, project: project)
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
        return try await terminals.restart(params.terminalID, cols: params.cols, rows: params.rows, session: current, project: project)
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
                if worktreeExists == false {
                    session.status = .missing
                } else if worktreeExists == true, session.status == .missing {
                    session.status = .idle
                }
                if session.status == .running || session.status == .waiting {
                    // The turn died with the previous daemon; Claude's transcript keeps what it had produced.
                    session.status = .stopped
                    for index in session.agents.indices where session.agents[index].claudeSessionID != nil {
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
