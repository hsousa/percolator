import Foundation
import PercolatorProtocol
import os

/// Names a session created from its first prompt (the one-shot, #209).
protocol SessionNaming: Sendable {
    /// Called after insert when auto-naming applies; never awaited by create beyond this call, so it returns at once
    /// and runs the naming in a task of its own. `renameBranch` is true only for a new worktree whose branch nobody typed.
    func start(session: SessionID, prompt: String, match: ReferenceMatch?, renameBranch: Bool) async
    /// The person renamed or archived the session: its naming (if any) is no longer wanted.
    func cancel(session: SessionID) async
    /// A turn of `agent` ended successfully while the session carries a re-title marker (#303): try to name it again from
    /// the conversation (#612). Returns at once; the attempt runs in a task of its own.
    func retitle(session: SessionID, agent: AgentID) async
    /// `agent`'s conversation started with `prompt`, whose excerpt is its automatic name for now (#1621): generate a better
    /// one. Returns at once.
    func start(agent: AgentID, prompt: String) async
}

extension SessionNaming {
    func cancel(session: SessionID) async {}
    func retitle(session: SessionID, agent: AgentID) async {}
}

extension SessionManager {
    /// What `createSession` would make for the same parameters, without making it: no worktree, no state change.
    /// Shares `namingPlan` and `planWorkspace` with `createSession`, so the two cannot drift. `name` is the placeholder a
    /// prompt gives (nil when a name is typed) and `autoNamed` whether the one-shot would rename it (nil with no prompt).
    /// With neither a name nor a prompt it previews as the empty slug's placeholder (`Slug.make`), where create refuses.
    /// Advisory only: a concurrent create can take the name, and create re-runs the collision check.
    public func previewWorkspace(_ params: SessionPreviewParams) async throws -> WorkspacePreview {
        guard let project = await store.project(params.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such project \(params.projectID)")
        }
        let config = await configs.config(for: project)
        let naming = Self.namingPlan(name: params.name, prompt: params.prompt, autoName: nil, workspace: params.workspace, config: config)
        var preview: WorkspacePreview
        switch try await planWorkspace(project: project, slug: naming?.slug ?? Slug.make(""), request: params.workspace, config: config, reserve: false) {
        case .root:
            preview = WorkspacePreview(kind: .root)
        case let .newWorktree(directory, branch, _, _), let .existingBranch(directory, branch, _):
            preview = WorkspacePreview(kind: .worktree, branch: branch, directoryName: directory.lastPathComponent)
        case let .existingWorktree(path, branch):
            preview = WorkspacePreview(kind: .worktree, branch: branch, directoryName: URL(fileURLWithPath: path).lastPathComponent)
        }
        preview.name = naming?.placeholder
        preview.autoNamed = naming?.prompt == nil ? nil : naming?.autoNaming
        return preview
    }

    /// What a new session is called and what its workspace's slug comes from, decided before anything exists.
    private struct NamingPlan {
        var name: String
        /// The worktree directory's (and derived branch's) slug: the typed name's, else the prompt's placeholder slug.
        var slug: String
        /// The trimmed prompt; nil when there is none.
        var prompt: String?
        /// The name when it came from the prompt (nil for a typed name).
        var placeholder: String?
        /// The configured reference the prompt matched; only looked for when the prompt names the session.
        var match: ReferenceMatch?
        /// The one-shot renames the session: a prompt, no typed name, and `autoName` (the request's, else config's) on.
        var autoNaming: Bool
    }

    /// Nil when there is neither a name nor a prompt (both trimmed), except on an existing branch: that session is named
    /// after its branch (#612: `NameNormalizer.branchTitle`, else the branch itself).
    private static func namingPlan(
        name rawName: String, prompt rawPrompt: String?, autoName: Bool?, workspace: WorkspaceRequest?, config: ResolvedConfig
    ) -> NamingPlan? {
        let typed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPrompt = rawPrompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let prompt = trimmedPrompt.isEmpty ? nil : trimmedPrompt
        if !typed.isEmpty {
            return NamingPlan(name: typed, slug: Slug.make(typed), prompt: prompt, placeholder: nil, match: nil, autoNaming: false)
        }
        guard let prompt else {
            guard case let .existingBranch(branch)? = workspace, !branch.isEmpty else { return nil }
            let name = NameNormalizer.branchTitle(branch) ?? branch
            return NamingPlan(name: name, slug: Slug.make(name), prompt: nil, placeholder: name, match: nil, autoNaming: false)
        }
        let match = ReferenceMatcher.match(prompt, references: config.autoName.matchReferences)
        let name = NameNormalizer.placeholderName(prompt: prompt, match: match)
        return NamingPlan(
            name: name, slug: NameNormalizer.placeholderBranchSlug(prompt: prompt, match: match), prompt: prompt,
            placeholder: name, match: match, autoNaming: autoName ?? config.autoName.enabled
        )
    }

    /// Where a new session's workspace will be, decided but not made.
    private enum WorkspacePlan {
        case root
        /// `slot`: a pool slot (#748) reserved for it; nil = a per-session folder (`worktrees.reuse` off).
        case newWorktree(directory: URL, branch: String, baseRef: String, slot: SlotUse?)
        /// A new worktree at `directory` on the person's existing local `branch`.
        case existingBranch(directory: URL, branch: String, slot: SlotUse?)
        case existingWorktree(path: String, branch: String?)

        /// The pool slot the plan reserved, to give back when the create fails before touching it.
        var reservedSlot: (directory: URL, use: SlotUse)? {
            switch self {
            case let .newWorktree(directory, _, _, slot?), let .existingBranch(directory, _, slot?): (directory, slot)
            default: nil
            }
        }

        var isRoot: Bool {
            if case .root = self { true } else { false }
        }

        /// Making it runs a checkout (`git worktree add`): the slow step a `.creating` session covers (#667).
        var needsCheckout: Bool {
            switch self {
            case .newWorktree, .existingBranch: true
            case .root, .existingWorktree: false
            }
        }
    }

    /// Fetches the default branch when `request` makes a new worktree from it (#1342): no base configured, and none
    /// picked or the picked one is what the default would be (the branch picker's first row sends it by name).
    private func fetchDefaultBase(for request: WorkspaceRequest?, config: ResolvedConfig, repository: URL) async {
        guard config.configuredBaseRef == nil else { return }
        switch request {
        case nil:
            guard config.defaultWorkspace != .root else { return }
        case .newWorktree(_, nil):
            break
        case let .newWorktree(_, picked?):
            guard await picked == newWorktreeBase(config: config, repository: repository) else { return }
        default:
            return
        }
        await worktrees.fetchDefaultBase(repository: repository)
    }

    /// The default (`useRoot` / `request`) and the worktree branch/directory selection (slug, collision suffix,
    /// explicit or existing branch), shared by `createSession` and `previewWorkspace`. Creates nothing.
    /// `reserve`: a pool slot picked for the plan is marked held (create; the caller holds the project's create slot);
    /// false only peeks (preview).
    private func planWorkspace(
        project: Project, slug: String, request: WorkspaceRequest?, config: ResolvedConfig, reserve: Bool
    ) async throws -> WorkspacePlan {
        let projectURL = URL(fileURLWithPath: project.path, isDirectory: true)
        let useRoot = config.defaultWorkspace == .root || !project.isGitRepository
        let pooled = config.worktreeReuse.enabled
        switch request ?? (useRoot ? .root : .newWorktree(branch: nil, baseRef: nil)) {
        case .root:
            return .root

        case let .newWorktree(branch, baseRef):
            guard project.isGitRepository else {
                throw ProtocolError(code: .invalidRequest, message: "\(project.name) is not a git repository")
            }
            let requested = if let baseRef { baseRef } else { await newWorktreeBase(config: config, repository: projectURL) }
            let base = await recordedBase(requested, repository: projectURL)
            let worktreeRoot = try await worktreeRoot(for: project, config: config)
            if pooled {
                // A slot's folder is never named after the session: only the branch can collide.
                let branchName: String
                if let branch {
                    if let violation = BranchNameRules.violation(branch) {
                        throw ProtocolError(code: .invalidBranchName, message: "Invalid branch name \"\(branch)\": \(violation)")
                    }
                    // Checked here, not left to `switch -c`: a refusal there would read as a broken slot.
                    if try await mappingGitErrors({ try await worktrees.branchExists(repository: projectURL, branch: branch) }) {
                        throw ProtocolError(code: .branchExists, message: "A branch named \(branch) already exists")
                    }
                    branchName = branch
                } else {
                    var suffix = 1
                    var candidate = config.branchPrefix + slug
                    // A branch name git can't check is left to `checkBranchNameWithGit` below, which reports it.
                    while (try? await worktrees.branchExists(repository: projectURL, branch: candidate)) == true {
                        suffix += 1
                        candidate = config.branchPrefix + "\(slug)-\(suffix)"
                    }
                    branchName = candidate
                }
                try await checkBranchNameWithGit(branchName, repository: projectURL)
                let registered = try await mappingGitErrors { try await worktrees.list(repository: projectURL) }
                let slot = await pickSlot(
                    project: project.id, root: worktreeRoot, registered: registered, reserve: reserve, wipe: config.worktreeReuse.wipe
                )
                return .newWorktree(directory: slot.directory, branch: branchName, baseRef: base, slot: slot.use)
            }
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
            try await checkBranchNameWithGit(branchName, repository: projectURL)
            return .newWorktree(directory: directory, branch: branchName, baseRef: base, slot: nil)

        case let .existingBranch(branch):
            guard project.isGitRepository else {
                throw ProtocolError(code: .invalidRequest, message: "\(project.name) is not a git repository")
            }
            let branches = try await mappingGitErrors { try await worktrees.localBranches(repository: projectURL) }
            guard branches.contains(branch) else {
                throw ProtocolError(code: .invalidRequest, message: "No branch \(branch) in \(project.name)")
            }
            let registered = try await mappingGitErrors { try await worktrees.list(repository: projectURL) }
            if let holder = registered.first(where: { !$0.isBare && $0.branch == branch }) {
                throw ProtocolError(code: .branchCheckedOut, message: "\(branch) is already checked out in \(holder.path)")
            }
            // The directory is named after the branch (not the session), suffixed while taken; the branch is never renamed
            // for it. A path git still has registered (a stale worktree whose folder is gone) is taken too, so a failed
            // checkout's cleanup can never remove or prune someone else's registration.
            let worktreeRoot = try await worktreeRoot(for: project, config: config)
            if pooled {
                let slot = await pickSlot(
                    project: project.id, root: worktreeRoot, registered: registered, reserve: reserve, wipe: config.worktreeReuse.wipe
                )
                return .existingBranch(directory: slot.directory, branch: branch, slot: slot.use)
            }
            let directory = try freeWorktreeDirectory(in: worktreeRoot, base: Slug.make(branch), registered: registered)
            return .existingBranch(directory: directory, branch: branch, slot: nil)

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
            // Reset and cleaned for every landing: work there would be lost.
            guard !Confinement.isInside(target, paths.mergeQueueRoot.canonicalized.path, caseInsensitive: projectURL.isOnCaseInsensitiveVolume) else {
                throw ProtocolError(code: .invalidRequest, message: "\(path) belongs to the merge queue")
            }
            guard !Confinement.isInside(target, paths.setupTestsRoot.canonicalized.path, caseInsensitive: projectURL.isOnCaseInsensitiveVolume) else {
                throw ProtocolError(code: .invalidRequest, message: "\(path) is a setup test, removed when it ends")
            }
            return .existingWorktree(path: target, branch: match.branch)
        }
    }

    /// Creates the session, then (with a prompt) starts its first turn through `prompt(_:)` and, when auto-naming
    /// applies, hands it to the namer. A first turn that can't start is answered as `promptError` and rolls nothing
    /// back; a failure before the session is ready leaves no session, worktree or branch Percolator made behind.
    /// A session that needs a checkout is stored as `.creating` before it starts (#667), so clients show it at once; it
    /// holds the session's operation guard until it is `.idle`, so nothing else acts on a half-made workspace.
    public func createSession(_ params: SessionCreateParams) async throws -> SessionCreated {
        try await createSession(params, parentID: nil)
    }

    /// `parentID`: set on the session in the same insert (`session.spawn`, #699), so a child never exists without its parent.
    /// `startedBy` = the parent's agent that asked for it.
    /// `promptSuffix` (#943) is added to the first prompt as sent; the name and the namer see the prompt without it.
    func createSession(
        _ params: SessionCreateParams, parentID: SessionID?, startedBy: AgentID? = nil, promptSuffix: String? = nil
    ) async throws -> SessionCreated {
        await adoptGitIfNeeded(params.projectID)
        // Counted with no suspension after the lookup: a removal marked before this refuses it, one marked after waits for it.
        guard let project = await store.project(params.projectID), beginProjectCreate(params.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such project \(params.projectID)")
        }
        defer { endProjectCreate(params.projectID) }
        let config = await configs.config(for: project)
        guard let naming = Self.namingPlan(name: params.name, prompt: params.prompt, autoName: params.autoName, workspace: params.workspace, config: config) else {
            throw ProtocolError(code: .invalidRequest, message: "Session name and prompt are empty")
        }
        // Before any worktree exists: a refused pin leaves nothing behind.
        // Request, then project (`"default"` is an explicit Default), then the host-wide default; a dangling one fails.
        // The account must belong to the provider the session will run, so that is read first (it is only resolved below).
        let fallbackDefault = await usableDefaultProvider(of: project)
        let providerID = params.provider ?? fallbackDefault ?? .claude
        let accountID = try await accountForNewSession(request: params.accountID, project: project, provider: providerID)
        // Also before any worktree: stored explicitly, so a later project default never changes what this agent runs.
        let provider = try await resolveProvider(request: providerID, project: project)
        // The core agent's own settings (#866), checked against what its provider accepts, before any worktree too.
        let settings = params.settings.flatMap { $0.isEmpty ? nil : $0 }
        if let settings { try await validateSettings(settings, provider: provider, project: project) }
        let projectURL = URL(fileURLWithPath: project.path, isDirectory: true)
        // Before the create slot, so a slow remote holds up no other create; before planning, so nothing sits between
        // the branch-name check and the checkout.
        if project.isGitRepository { await fetchDefaultBase(for: params.workspace, config: config, repository: projectURL) }
        // One create per project from planning to checkout, so concurrent creates pick distinct slugs.
        await beginCreate(in: project.id)
        var holdsCreate = true
        defer { if holdsCreate { endCreate(in: project.id) } }
        // A client-minted id (128): this host's, lower-case UUID, never a session's already.
        let sessionID = params.sessionID ?? SessionID(host: hostID)
        if params.sessionID != nil {
            guard sessionID.host == hostID, UUID(uuidString: sessionID.local) != nil, sessionID.local == sessionID.local.lowercased() else {
                throw ProtocolError(code: .invalidRequest, message: "Session id \(sessionID) is not a new id of this host")
            }
            guard await store.session(sessionID) == nil else {
                throw ProtocolError(code: .invalidRequest, message: "Session \(sessionID) already exists")
            }
        }
        // Pending attachments (#907): refused here, inside the create slot and before any checkout, so the files stay for a retry.
        // The id is claimed host-wide until the create ends (the agent exists by then, or the create failed).
        let claimedAgent = try claimPendingAgent(params)
        defer { if let claimedAgent { agents.pendingClaims.release(claimedAgent) } }
        let pendingAttachments = try await checkPendingCreate(params, in: project.id)
        let plan = try await planWorkspace(project: project, slug: naming.slug, request: params.workspace, config: config, reserve: true)

        // Where a root session's Diff tab Session scope starts (#1154); nil outside git or without commits.
        let startHead = plan.isRoot && project.isGitRepository ? await startHead(of: projectURL) : nil
        var workItem = params.workItem
        if workItem == nil, let prompt = naming.prompt {
            workItem = await PromptWorkItem.item(
                in: prompt, references: config.autoName.matchReferences, remotes: project.remotes ?? [], projects: await store.projects
            ) { [worktrees] in
                await worktrees.ghDefaults(repository: projectURL)
            }
        }
        let timestamp = now()
        var agent = Agent(id: params.agentID ?? AgentID(host: hostID), conversationID: nil, previousConversationIDs: [], provider: provider, accountID: accountID)
        agent.settings = settings
        // The session's placeholder, when a generated name will replace both (`rename`): one naming, not two.
        agent.title = naming.prompt.flatMap(Self.agentTitle(from:)).map { naming.autoNaming ? naming.name : $0 }
        var session = Session(
            id: sessionID,
            projectID: project.id,
            name: naming.name,
            workspace: Self.plannedWorkspace(plan),
            status: plan.needsCheckout ? .creating : .idle,
            agents: [agent],
            createdAt: timestamp,
            lastActivityAt: timestamp,
            // Pending only when something will name it (no namer: `PERCOLATOR_AUTONAME=0`, or tests).
            namePending: naming.autoNaming && namer != nil ? true : nil,
            parentID: parentID,
            startHead: startHead,
            parentAgentID: startedBy,
            workItem: workItem
        )
        // A fresh id: never busy. Held until the session is ready, so an archive, prompt or terminal is refused meanwhile.
        try await beginOperation(on: session.id)
        var holdsOperation = true
        defer { if holdsOperation { endOperation(on: session.id) } }
        do {
            try await store.insert(session)
        } catch {
            if let reserved = plan.reservedSlot { unreserveSlot(reserved.directory, use: reserved.use, in: project.id) }
            throw error
        }
        let workspace: Workspace
        do {
            workspace = try await makeWorkspace(plan, project: project)
        } catch {
            // A failed checkout cleans up after itself: only the `.creating` session is left to drop.
            await discardUnreadySession(session.id)
            throw error
        }
        endCreate(in: project.id)
        holdsCreate = false
        if plan.needsCheckout {
            do {
                session = try await store.updateSession(session.id) { [workspace] in
                    $0.workspace = workspace
                    $0.status = .idle
                }
            } catch {
                // Don't leave a worktree (and a branch Percolator made) behind that no session knows about.
                if case let .worktree(path, branch, baseRef, true) = workspace {
                    await removeOrphanedWorktree(
                        repository: projectURL, path: URL(fileURLWithPath: path, isDirectory: true), branch: baseRef == nil ? nil : branch
                    )
                }
                await discardUnreadySession(session.id)
                throw error
            }
        }
        endOperation(on: session.id)
        holdsOperation = false

        // Worktree setup (ADR 0047) for a checkout this create made: copy and link before the agent starts; with `wait`, the
        // first prompt goes only once the command exited 0 (else the session stays idle with the Setup terminal open).
        // Either way `checkoutReady` runs first (#1517).
        let setupRun: SetupRun?
        if plan.needsCheckout {
            // A branch that was there may be older than the setup (#1731).
            let isOldBranch = if case .existingBranch = plan { true } else { false }
            setupRun = await startWorktreeSetup(session, project: project, config: config, isNewWorktree: !isOldBranch)
        } else {
            await checkoutReady?(session, project)
            setupRun = nil
        }
        let holdsPrompt = setupRun?.runsCommand == true && config.worktreeSetup.wait
        if let setupRun, !holdsPrompt { Task { _ = await self.finishWorktreeSetup(setupRun) } }

        var promptError: ProtocolError?
        if naming.prompt != nil || !pendingAttachments.isEmpty {
            // Sent as typed (indentation, trailing newline); the trimmed text only names the session.
            let first = AgentPromptParams(
                agentID: agent.id, text: (params.prompt ?? naming.prompt ?? "") + (promptSuffix ?? ""), attachments: pendingAttachments.isEmpty ? nil : pendingAttachments)
            if let setupRun, holdsPrompt {
                let sessionID = session.id
                Task {
                    guard await self.finishWorktreeSetup(setupRun) else { return }
                    do { try await self.prompt(first, origin: nil, next: nil, byPerson: parentID == nil) } catch {
                        Self.logger.error("First prompt of \(sessionID, privacy: .public) after setup failed: \(String(describing: error), privacy: .public)")
                    }
                }
            } else {
                do {
                    try await self.prompt(first, origin: nil, next: nil, byPerson: parentID == nil)
                } catch let error as ProtocolError {
                    promptError = error
                } catch {
                    promptError = ProtocolError(code: .internalError, message: "\(error)")
                }
            }
        }
        if naming.autoNaming, let prompt = naming.prompt {
            // The branch is the one-shot's only for a new worktree whose branch nobody typed (an existing branch is the person's).
            var typedBranch = false
            if case .newWorktree(_?, _) = params.workspace { typedBranch = true }
            var generatedBranch = false
            if case .worktree(_, _, _?, true) = workspace { generatedBranch = !typedBranch }
            await namer?.start(session: session.id, prompt: prompt, match: naming.match, renameBranch: generatedBranch)
        } else if let prompt = naming.prompt, params.autoName != false {
            await namer?.start(agent: agent.id, prompt: prompt)
        }
        await agents.refreshProviders()
        return SessionCreated(session: await store.session(session.id) ?? session, promptError: promptError)
    }

    /// The checkout's `HEAD` commit, a root session's `startHead` (#1154); nil without commits or on any git failure (the
    /// session then diffs from `HEAD`, as before).
    func startHead(of checkout: URL) async -> String? {
        guard let commit = try? await worktrees.headCommit(of: checkout), DiffCommit.isValidSHA(commit) else { return nil }
        return commit
    }

    /// The project's default provider while it is registered and can run here, else nil: a request that names no provider
    /// then falls back to Claude instead of failing, since the default isn't something the person asked for this time.
    func usableDefaultProvider(of project: Project) async -> ProviderID? {
        guard let id = project.defaultProvider else { return nil }
        return await agents.registeredProviderInfo(id, project: project)?.available == true ? id : nil
    }

    /// The provider a new session's agent runs: the request's, else the project's default while it can run, else Claude.
    /// `providerUnavailable` (with the reason) when the requested one (or Claude) isn't registered or can't run here now.
    func resolveProvider(request: ProviderID?, project: Project) async throws -> ProviderID {
        let id = if let request { request } else { await usableDefaultProvider(of: project) ?? .claude }
        let info = await agents.providerInfo(id, project: project)
        guard info.available else {
            // The host's list may be stale (a binary installed or removed since it was published).
            await agents.refreshProviders()
            throw ProtocolError(code: .providerUnavailable, message: info.unavailableReason ?? "\(info.displayName) isn't available")
        }
        return id
    }

    /// Plans and makes the workspace, one create per project at a time (so concurrent creates pick distinct slugs).
    /// A failed checkout of an existing branch leaves no worktree behind (and never touches the branch).
    func makeWorkspace(project: Project, slug: String, request: WorkspaceRequest?, config: ResolvedConfig) async throws -> Workspace {
        await beginCreate(in: project.id)
        defer { endCreate(in: project.id) }
        return try await makeWorkspace(planWorkspace(project: project, slug: slug, request: request, config: config, reserve: true), project: project)
    }

    /// Unarchive's checkout (#749) of `branch` into a new worktree like a create's (a pool slot, or a per-session folder
    /// with reuse off), inside the project's create slot. `exists`: the branch is still there (checked out as is), else a
    /// new branch of that name is made at `baseRef` (nil: the configured one). Returns the made worktree's path and the
    /// `baseRef` it was branched from (nil for an existing branch). Fails like a create, leaving nothing behind.
    func checkOutAgain(
        project: Project, branch: String, exists: Bool, baseRef: String?, config: ResolvedConfig
    ) async throws -> (path: String, baseRef: String?) {
        let request: WorkspaceRequest = exists ? .existingBranch(name: branch) : .newWorktree(branch: branch, baseRef: baseRef)
        var slug = Slug.make(branch)
        if !exists, !config.worktreeReuse.enabled {
            // A named new worktree's folder is `<root>/<slug>` with no suffix; a restore takes the first free one instead.
            let registered = try await mappingGitErrors {
                try await worktrees.list(repository: URL(fileURLWithPath: project.path, isDirectory: true))
            }
            slug = try await freeWorktreeDirectory(in: worktreeRoot(for: project, config: config), base: slug, registered: registered).lastPathComponent
        }
        let plan = try await planWorkspace(project: project, slug: slug, request: request, config: config, reserve: true)
        guard case let .worktree(path, _, madeBase, _) = try await makeWorkspace(plan, project: project) else {
            throw ProtocolError(code: .internalError, message: "Unexpected workspace for \(branch)")
        }
        return (path, exists ? nil : madeBase)
    }

    /// Drops a session stored as `.creating` whose workspace couldn't be made. Best effort: the create is already failing,
    /// and a session left behind is dropped or made `.idle` on the next start (`reconcile`).
    private func discardUnreadySession(_ id: SessionID) async {
        do {
            try await store.removeSession(id)
            await agents.conversations.deleteConversations(sessionID: id)
        } catch {
            Self.logger.error("Couldn't remove unfinished session \(id, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The workspace `plan` will be once made: what a session stored before the checkout runs carries.
    private static func plannedWorkspace(_ plan: WorkspacePlan) -> Workspace {
        switch plan {
        case .root: .root
        case let .newWorktree(directory, branch, baseRef, _): .worktree(path: directory.canonicalized.path, branch: branch, baseRef: baseRef, owned: true)
        // Owned with a nil baseRef: Percolator makes the worktree, but the branch is the person's (archive keeps it).
        case let .existingBranch(directory, branch, _): .worktree(path: directory.canonicalized.path, branch: branch, baseRef: nil, owned: true)
        case let .existingWorktree(path, branch): .worktree(path: path, branch: branch, baseRef: nil, owned: false)
        }
    }

    /// Makes the planned workspace (its checkout, if any) and returns it (`plannedWorkspace`, its path canonicalized once
    /// it exists). The caller holds the project's create slot.
    private func makeWorkspace(_ plan: WorkspacePlan, project: Project) async throws -> Workspace {
        let projectURL = URL(fileURLWithPath: project.path, isDirectory: true)
        switch plan {
        case .root, .existingWorktree:
            break
        case let .newWorktree(directory, branchName, base, slot):
            await beforeWorktreeAdd?(directory)
            if let slot {
                let made = try await makeSlot(directory, use: slot, project: project, newBranch: branchName, baseRef: base, existingBranch: nil)
                return .worktree(path: made.canonicalized.path, branch: branchName, baseRef: base, owned: true)
            }
            try await mappingGitErrors {
                try await worktrees.add(repository: projectURL, path: directory, branch: branchName, baseRef: base)
            }
        case let .existingBranch(directory, branch, slot):
            await beforeWorktreeAdd?(directory)
            if let slot {
                let made = try await makeSlot(directory, use: slot, project: project, newBranch: nil, baseRef: nil, existingBranch: branch)
                return .worktree(path: made.canonicalized.path, branch: branch, baseRef: nil, owned: true)
            }
            do {
                try await worktrees.addExisting(repository: projectURL, path: directory, branch: branch)
            } catch {
                await removeOrphanedWorktree(repository: projectURL, path: directory, branch: nil)
                if let error = error as? GitError {
                    if WorktreeService.isAlreadyCheckedOut(error) {
                        throw ProtocolError(code: .branchCheckedOut, message: "\(branch) is already checked out in another worktree")
                    }
                    throw ProtocolError(code: .gitFailed, message: error.description)
                }
                throw ProtocolError(code: .gitFailed, message: error.localizedDescription)
            }
        }
        return Self.plannedWorkspace(plan)
    }

    /// `project`'s worktree folder, refused (`invalidRequest`) inside a hidden home folder or another registered project (#526).
    func worktreeRoot(for project: Project, config: ResolvedConfig) async throws -> URL {
        let others = await store.projects.filter { $0.id != project.id }.map(\.path)
        return try config.worktreeDirectory(projectName: project.folderLabel, paths: paths, otherProjectRoots: others)
    }

    /// The first of `<root>/<base>`, `<base>-2`, … up to `maxBranchSuffix` that neither exists nor is a path git still has
    /// registered (`registered`: a stale worktree whose folder is gone), so a failed add's cleanup can never remove or
    /// prune someone else's registration. Shared by `.existingBranch` creates and `.newWorktree` forks.
    func freeWorktreeDirectory(in root: URL, base: String, registered: [WorktreeInfo]) throws -> URL {
        let registeredPaths = Set(registered.map { URL(fileURLWithPath: $0.path, isDirectory: true).canonicalized.path })
        for suffix in 1 ... max(maxBranchSuffix, 1) {
            let directory = root.appending(path: suffix == 1 ? base : "\(base)-\(suffix)", directoryHint: .isDirectory)
            if !FileManager.default.fileExists(atPath: directory.path), !registeredPaths.contains(directory.canonicalized.path) {
                return directory
            }
        }
        let last = maxBranchSuffix > 1 ? "\(base)-\(maxBranchSuffix)" : base
        throw ProtocolError(code: .invalidRequest, message: "Worktree directories \(base) to \(last) all exist in \(root.path)")
    }

    /// Best effort: the caller is already failing, and a leftover worktree is no worse than before. `branch` is deleted
    /// only when Percolator made it (nil for an existing branch's worktree). A directory git left without registering it
    /// is removed only while empty.
    func removeOrphanedWorktree(repository: URL, path: URL, branch: String?) async {
        try? await worktrees.remove(repository: repository, path: path, force: true)
        // Only for a worktree Percolator branched: prune is repository-wide, and an existing branch's failed checkout
        // registered nothing, so it must not prune other stale registrations (`remove` deregistered an inserted one).
        if branch != nil { try? await worktrees.prune(repository: repository) }
        await BlockingIO.runToCompletion {
            if let contents = try? FileManager.default.contentsOfDirectory(atPath: path.path), contents.isEmpty {
                try? FileManager.default.removeItem(at: path)
            }
        }
        if let branch {
            try? await worktrees.deleteBranch(repository: repository, branch: branch, force: true)
        }
        // A pool slot removed here is out of the pool (#748).
        await dropPoolSlot(at: path.path)
    }
}
