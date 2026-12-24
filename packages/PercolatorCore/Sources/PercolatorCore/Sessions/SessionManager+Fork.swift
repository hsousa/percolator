import Foundation
import PercolatorProtocol

extension SessionManager {
    /// `session.fork` (#147): a new session in the source's project whose agent continues `params.agentID`'s conversation
    /// up to and including the finished turn holding reply `params.messageID`. The source is never changed. The new agent
    /// inherits that agent's account pin, provider and settings; its conversation id is stored with a transcript already
    /// written, so its first launch resumes it (`canResume`) lazily, like a restored session. No prompt is sent and no
    /// one-shot names it. A failure leaves no worktree, branch or transcript it made.
    public func forkSession(_ params: SessionForkParams) async throws -> SessionCreated {
        let name = params.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ProtocolError(code: .invalidRequest, message: "Session name is empty") }
        guard let source = await store.session(params.sessionID),
              let agent = source.agents.first(where: { $0.id == params.agentID }) else {
            throw ProtocolError(code: .notFound, message: "No agent \(params.agentID) in session \(params.sessionID)")
        }
        try Self.checkForkable(source)
        // Counted with no suspension after the lookup, like `createSession`: a removal marked before refuses it.
        guard let project = await store.project(source.projectID), beginProjectCreate(project.id) else {
            throw ProtocolError(code: .notFound, message: "No such project \(source.projectID)")
        }
        defer { endProjectCreate(project.id) }
        let info = await agents.providerInfo(agent.resolvedProvider, project: project)
        guard info.fork else {
            throw ProtocolError(code: .providerUnavailable, message: "\(info.displayName) can't fork a conversation")
        }
        guard agent.conversationID != nil || !agent.previousConversationIDs.isEmpty else {
            throw ProtocolError(code: .forkPointNotFound, message: "This agent has no conversation yet")
        }
        let sourceURL = source.workspace(in: project)
        if case .worktree = source.workspace, !FileManager.default.fileExists(atPath: sourceURL.path) {
            throw ProtocolError(code: .worktreeMissing, message: "\(source.name)'s worktree was removed")
        }
        let projectURL = URL(fileURLWithPath: project.path, isDirectory: true)
        let workspace = try await forkWorkspace(params.workspace, source: source, sourceURL: sourceURL, project: project, name: name)
        let destinationURL: URL = switch workspace {
        case .root: projectURL
        case let .worktree(path, _, _, _): URL(fileURLWithPath: path, isDirectory: true)
        }
        let conversationID = UUID().uuidString.lowercased()
        // nil outside git or on a detached HEAD: the transcript's `gitBranch` values are then left as they were.
        let branch = (try? await worktrees.currentBranch(worktree: destinationURL)) ?? nil
        let forkedID = AgentID(host: hostID)
        let transcript: URL
        do {
            transcript = try await agents.forkConversation(
                of: agent, in: source, project: project, messageID: params.messageID,
                into: ConversationForkDestination(conversationID: conversationID, workspace: destinationURL, branch: branch),
                forkedAgent: forkedID
            ).file
        } catch {
            await discardForkWorktree(workspace, repository: projectURL)
            throw error
        }
        // A fork into the root keeps its root source's start (the same work goes on); one from a worktree starts now (#1154).
        let startHead: String? = switch (workspace, source.workspace) {
        case (.root, .root): source.startHead
        case (.root, _): await startHead(of: projectURL)
        default: nil
        }
        let timestamp = now()
        let forked = Agent(
            id: forkedID, conversationID: conversationID, previousConversationIDs: [], settings: agent.settings,
            provider: agent.provider, accountID: agent.accountID, title: agent.title
        )
        let session = Session(
            id: SessionID(host: hostID), projectID: project.id, name: name, workspace: workspace, status: .idle, agents: [forked],
            createdAt: timestamp, lastActivityAt: timestamp, xcode: source.xcode, startHead: startHead
        )
        // Before the insert publishes the fork: a prompt sent the moment it appears must find its open conversation.
        await agents.conversations.fork(
            source: params.agentID, messageID: params.messageID, into: forkedID, of: session, providerConversationID: conversationID
        )
        do {
            if let hook = beforeForkInsert { await hook() }
            try await recheckForkSource(params.sessionID, agentID: params.agentID)
            try await store.insert(session)
        } catch {
            await agents.conversations.deleteConversations(sessionID: session.id)
            await BlockingIO.runToCompletion { try? FileManager.default.removeItem(at: transcript) }
            await agents.discardForkCopies(forkedID, in: source)
            await discardForkWorktree(workspace, repository: projectURL)
            throw error
        }
        // A new worktree is a fresh checkout (ADR 0047); `.same` shares one already set up.
        if case .newWorktree = params.workspace { await setUpCheckout(session) }
        return SessionCreated(session: await store.session(session.id) ?? session)
    }

    /// The refusal that depends only on the source as read: archived (`invalidRequest`).
    private static func checkForkable(_ source: Session) throws {
        guard source.status != .archived else { throw ProtocolError(code: .invalidRequest, message: "\(source.name) is archived") }
    }

    /// Re-reads the source right before the fork is inserted: it may have been archived (or its worktree removed) while
    /// the transcript and worktree were being made. Same codes as the early checks.
    func recheckForkSource(_ sessionID: SessionID, agentID: AgentID) async throws {
        guard let source = await store.session(sessionID), source.agents.contains(where: { $0.id == agentID }) else {
            throw ProtocolError(code: .notFound, message: "No agent \(agentID) in session \(sessionID)")
        }
        try Self.checkForkable(source)
        if case let .worktree(path, _, _, _) = source.workspace, !FileManager.default.fileExists(atPath: path) {
            throw ProtocolError(code: .worktreeMissing, message: "\(source.name)'s worktree was removed")
        }
    }

    /// `.same`: the source's workspace (a worktree the fork never owns, so removing the fork never removes it).
    /// `.newWorktree`: a new worktree on `branch` from the source's HEAD, in the first free `<slug>`, `<slug>-2`, …
    /// directory, with the source's uncommitted state copied in; a failed copy removes it again.
    private func forkWorkspace(
        _ request: ForkWorkspace, source: Session, sourceURL: URL, project: Project, name: String
    ) async throws -> Workspace {
        switch request {
        case .same:
            switch source.workspace {
            case .root: return .root
            case let .worktree(path, branch, _, _): return .worktree(path: path, branch: branch, baseRef: nil, owned: false)
            }
        case let .newWorktree(branch):
            guard project.isGitRepository else {
                throw ProtocolError(code: .invalidRequest, message: "\(project.name) is not a git repository")
            }
            if let violation = BranchNameRules.violation(branch) {
                throw ProtocolError(code: .invalidBranchName, message: "Invalid branch name \"\(branch)\": \(violation)")
            }
            let projectURL = URL(fileURLWithPath: project.path, isDirectory: true)
            if try await mappingGitErrors({ try await worktrees.branchExists(repository: projectURL, branch: branch) }) {
                throw ProtocolError(code: .branchExists, message: "A branch named \(branch) already exists")
            }
            let head = try await mappingGitErrors { try await worktrees.headCommit(of: sourceURL) }
            let config = await configs.config(for: project)
            // Pooled (#748) the folder is a slot: the slug only names the branch, which is given here anyway.
            var slug = Slug.make(name)
            if !config.worktreeReuse.enabled {
                let root = try await worktreeRoot(for: project, config: config)
                let registered = try await mappingGitErrors { try await worktrees.list(repository: projectURL) }
                slug = try freeWorktreeDirectory(in: root, base: slug, registered: registered).lastPathComponent
            }
            let workspace = try await makeWorkspace(
                project: project, slug: slug, request: .newWorktree(branch: branch, baseRef: head), config: config
            )
            guard case let .worktree(path, _, _, _) = workspace else { return workspace }
            do {
                try await mappingGitErrors {
                    try await worktrees.copyWorkingState(from: sourceURL, to: URL(fileURLWithPath: path, isDirectory: true))
                }
            } catch {
                await discardForkWorktree(workspace, repository: projectURL)
                throw error
            }
            return workspace
        }
    }

    /// Removes a worktree (and its branch) the fork made; nothing for a workspace it doesn't own.
    private func discardForkWorktree(_ workspace: Workspace, repository: URL) async {
        guard case let .worktree(path, branch, _, true) = workspace else { return }
        await removeOrphanedWorktree(repository: repository, path: URL(fileURLWithPath: path, isDirectory: true), branch: branch)
    }
}
