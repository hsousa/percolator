import Foundation
import PercolatorProtocol

/// Owns project registration and the session lifecycle (create, archive, reconcile).
public actor SessionManager {
    private let store: StateStore
    private let hub: EventHub
    private let worktrees: WorktreeService
    private let configLoader: ConfigLoader
    private let paths: PercolatorPaths
    private let hostID: HostID
    private let now: @Sendable () -> Date

    public init(
        store: StateStore,
        hub: EventHub,
        worktrees: WorktreeService,
        configLoader: ConfigLoader,
        paths: PercolatorPaths,
        hostID: HostID,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.hub = hub
        self.worktrees = worktrees
        self.configLoader = configLoader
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
        if let existing = await store.projects.first(where: { $0.path == root.path }) {
            return existing
        }
        let project = Project(id: ProjectID(host: hostID), name: root.lastPathComponent, path: root.path, isGitRepository: isGit)
        try await store.save(project)
        await hub.publish(.projectUpserted(project))
        return project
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
        let config = await config(for: project)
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
            workspace = .worktree(path: target, branch: match.branch ?? "", baseRef: nil, owned: false)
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
        try await store.save(session)
        await hub.publish(.sessionUpserted(session))
        return session
    }

    public func archiveSession(_ params: SessionArchiveParams) async throws -> Session {
        guard var session = await store.session(params.sessionID),
              let project = await store.project(session.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such session \(params.sessionID)")
        }
        if params.removeWorktree, case let .worktree(path, branch, _, owned) = session.workspace, owned {
            let repository = URL(fileURLWithPath: project.path, isDirectory: true)
            let worktree = URL(fileURLWithPath: path, isDirectory: true)
            try await mappingGitErrors {
                // Refuse up front so a failure can't leave the worktree removed but the session un-archived.
                if !params.force, try await worktrees.isBranchMerged(repository: repository, branch: branch) == false {
                    throw ProtocolError(code: .workspaceDirty, message: "\(session.name)'s branch \(branch) has unmerged commits")
                }
                if FileManager.default.fileExists(atPath: path) {
                    if !params.force, try await worktrees.hasUncommittedChanges(worktree) {
                        throw ProtocolError(code: .workspaceDirty, message: "\(session.name) has uncommitted changes")
                    }
                    try await worktrees.remove(repository: repository, path: worktree, force: params.force)
                }
                try await worktrees.prune(repository: repository)
                try await worktrees.deleteBranch(repository: repository, branch: branch, force: params.force)
            }
        }
        session.status = .archived
        session.lastActivityAt = now()
        try await store.save(session)
        await hub.publish(.sessionUpserted(session))
        return session
    }

    /// Surfaces git failures (and launch failures such as a missing working directory) as the protocol's `gitFailed` domain error.
    /// The project's resolved config; the local layer is trusted only when git doesn't track it (#26).
    private func config(for project: Project) async -> ResolvedConfig {
        guard project.isGitRepository else { return configLoader.load(repositoryRoot: nil).config }
        let root = URL(fileURLWithPath: project.path, isDirectory: true)
        let local = root.appending(path: ConfigLoader.localFileName)
        let trusted = FileManager.default.fileExists(atPath: local.path) ? !(await worktrees.isTracked(local, repository: root)) : false
        return configLoader.load(repositoryRoot: root, trustsLocalLayer: trusted).config
    }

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

    /// Brings stored status in line with reality after a (re)start: nothing is running yet,
    /// and worktrees may have been deleted or restored outside Percolator.
    public func reconcile() async throws {
        for session in await store.snapshot.sessions where session.status != .archived {
            var updated = session
            if case let .worktree(path, _, _, _) = session.workspace {
                let exists = FileManager.default.fileExists(atPath: path)
                if !exists {
                    updated.status = .missing
                } else if session.status == .missing {
                    updated.status = .idle
                }
            }
            if [.creating, .running, .waiting].contains(updated.status) {
                updated.status = .idle
            }
            guard updated != session else { continue }
            try await store.save(updated)
            await hub.publish(.sessionUpserted(updated))
        }
    }
}
