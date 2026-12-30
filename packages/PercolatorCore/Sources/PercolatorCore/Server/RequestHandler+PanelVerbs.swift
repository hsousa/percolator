import Foundation
import PercolatorProtocol

extension RequestHandler {
    /// Runs one panel verb a person's click named (#1424, ADR 0050), in the panel tab's session. Only `PanelService.act`
    /// calls it, after checking the click against the tab's tree; never reachable from a tool or from panel output alone.
    /// Every tab it opens is revealed (the person asked for it), and answered as `.opened`: the window that clicked goes to it.
    /// What only the client can do comes back as an effect.
    func performPanelVerb(_ command: PanelCommand, in target: PanelTabTarget) async throws -> PanelService.VerbOutcome {
        switch command {
        case .copy(let text):
            return .done(.copy(text))
        case .settingsOpen:
            return .done(.settings)
        case .refresh:
            await panels?.rerun(target, trigger: .reload)
            return .done(nil)
        case .callback:
            // `PanelService` runs callbacks itself; one reaching here is a bug, not the panel's.
            throw ProtocolError(code: .internalError, message: "A panel callback can't run as a verb")
        case .panelOpen(let panel, let props, let region):
            let params = PanelOpenParams(sessionID: target.sessionID, panel: panel, props: props, region: region)
            try await panels?.requireDefinition(named: panel, in: target.sessionID)
            let tab = try await manager.openPanelTab(params)
            if let panels { _ = try await panels.view(of: PanelTabTarget(sessionID: target.sessionID, tabID: tab.id)) }
            _ = try await manager.revealTab(LayoutRevealParams(sessionID: target.sessionID, surface: .panel(tab.id)))
            return .opened(.panel(tab.id))
        case .openURL(let url):
            let tab = try await manager.openBrowser(BrowserOpenParams(sessionID: target.sessionID, url: url))
            // The program chose the URL, not the person (Browser AGENTS.md): the agent gate applies.
            await browser?.markAgentOpened(tab)
            _ = try await manager.revealTab(LayoutRevealParams(sessionID: target.sessionID, surface: .browser(tab)))
            return .opened(.browser(tab))
        case .openFile(let path, let line, let column):
            guard let files else { throw ProtocolError(code: .invalidRequest, message: "File previews aren't available") }
            let resolved = try await files.previewPath(target.sessionID, path: path, touchedByCaller: false)
            let tab = try await manager.openPreviewTab(path: resolved, region: nil, in: target.sessionID)
            let selection = line.map { EditorLineRange(line: $0, column: column) }
            _ = try await manager.revealTab(LayoutRevealParams(sessionID: target.sessionID, surface: .preview(tab.id), selection: selection))
            return .opened(.preview(tab.id))
        case .sessionCreate(let create):
            return try await createSession(create, from: target)
        case .sessionOpen(let session, let branch):
            return try await openSession(session, branch: branch, from: target)
        case .terminalRun(let run):
            switch try await manager.runPanelTerminal(run, tab: target.tabID, in: target.sessionID) {
            case .started(let info):
                _ = try await manager.revealTab(LayoutRevealParams(sessionID: target.sessionID, surface: .terminal(info.id)))
                return .opened(.terminal(info.id))
            case .busy(let info):
                // Shown, not run twice: the click fails with why, on the button.
                guard let info else { throw ProtocolError(code: .invalidRequest, message: "That command is already starting") }
                _ = try? await manager.revealTab(LayoutRevealParams(sessionID: target.sessionID, surface: .terminal(info.id)))
                throw ProtocolError(code: .invalidRequest, message: "\(info.name) is still running")
            }
        case .agentPrompt(let text):
            let agent = try await panelAgent(of: target)
            try await manager.prompt(AgentPromptParams(agentID: agent, text: text))
            _ = try? await manager.revealTab(LayoutRevealParams(sessionID: target.sessionID, surface: .agent(agent)))
            return .done(nil)
        case .composerInsert(let content):
            let agent = try await panelAgent(of: target)
            switch content {
            case .text(let text):
                return .done(.insert(PanelComposerInsert(agentID: agent, content: .text(text))))
            case .path(let path):
                guard let files, let attachments else {
                    throw ProtocolError(code: .invalidRequest, message: "Files can't be attached here")
                }
                let url = try await files.readableURL(target.sessionID, path: path)
                let info = try await attachments.ingest(file: url, agent: agent)
                return .done(.insert(PanelComposerInsert(agentID: agent, content: .attachment(info))))
            }
        }
    }

    /// THE agent a panel's `agent.prompt` and `composer.insert` reach: `Session.defaultAgent` (#1425, ADR 0056). A later `agent`
    /// field (gated by the manifest's `panelAPI`) picks another here.
    private func panelAgent(of target: PanelTabTarget) async throws -> AgentID {
        guard let session = await store.session(target.sessionID) else {
            throw ProtocolError(code: .notFound, message: "No such session \(target.sessionID)")
        }
        guard session.status != .archived else { throw ProtocolError(code: .invalidRequest, message: "\(session.name) is archived") }
        guard let agent = session.defaultAgent?.id else {
            throw ProtocolError(code: .invalidRequest, message: "\(session.name) has no agent")
        }
        return agent
    }

    /// `session.create`: in `project`, else the one project `remote` resolves to on this host (several or none: the
    /// person picks), else the panel's own project.
    private func createSession(_ create: PanelSessionCreate, from target: PanelTabTarget) async throws -> PanelService.VerbOutcome {
        let projects = await store.projects
        // Before anything is asked of the person or made.
        let workItem = try create.issue.map { address throws(ProtocolError) -> WorkItem in
            guard let item = WorkItemRecognizer.item(for: address, projects: projects) else {
                throw ProtocolError(code: .invalidRequest, message: "session.create's issue isn't an issue's address: \(address)")
            }
            return item
        }
        if let project = create.project {
            guard await store.project(project) != nil else { throw ProtocolError(code: .notFound, message: "No such project \(project)") }
            return try await created(create, on: workItem, in: project)
        }
        if let remote = create.remote {
            guard let key = RemoteKey(parsing: remote) else {
                throw ProtocolError(code: .invalidRequest, message: "session.create's remote isn't a git remote: \(remote)")
            }
            let matches = ProjectResolver.matches(key, in: projects)
            if matches.count == 1 { return try await created(create, on: workItem, in: matches[0].id) }
            return .pick(remote: remote, projects: matches.map(\.id), create: create)
        }
        return try await created(create, on: workItem, in: try await panelProject(of: target))
    }

    /// A branch that already exists is reused: its live session (the most recently active) is shown, else a new worktree
    /// checks it out (git refuses `-b` on it).
    private func created(_ create: PanelSessionCreate, on workItem: WorkItem?, in project: ProjectID) async throws -> PanelService.VerbOutcome {
        var params = create.params(in: project, workItem: workItem)
        if let branch = create.branch, await branchExists(branch, in: project) {
            if let live = await liveSession(on: branch, in: project) { return .done(.show(live.id)) }
            params.workspace = .existingBranch(name: branch)
        }
        return .done(.show(try await manager.createSession(params).session.id))
    }

    private func branchExists(_ branch: String, in project: ProjectID) async -> Bool {
        guard let path = await store.project(project)?.path else { return false }
        return (try? await manager.worktrees.branchExists(repository: URL(fileURLWithPath: path), branch: branch)) == true
    }

    private func liveSession(on branch: String, in project: ProjectID) async -> Session? {
        // Never the workspace, whose branch is only the folder's HEAD.
        let workspace = await store.project(project)?.workspaceSessionID
        let live = await store.sessions(in: project).filter { $0.id != workspace && $0.status != .archived && PanelService.branch(of: $0) == branch }
        return live.max(by: { ($0.lastActivityAt, $0.id.local) < ($1.lastActivityAt, $1.id.local) })
    }

    /// `session.open`: the session by id, else the panel's project's live session on `branch` (the most recently active),
    /// else a new one on that branch.
    private func openSession(_ id: SessionID?, branch: String?, from target: PanelTabTarget) async throws -> PanelService.VerbOutcome {
        if let id {
            guard let session = await store.session(id), session.status != .archived else {
                throw ProtocolError(code: .notFound, message: "No such session \(id)")
            }
            return .done(.show(session.id))
        }
        guard let branch else { throw ProtocolError(code: .invalidRequest, message: "session.open needs one of session or branch") }
        let project = try await panelProject(of: target)
        if let session = await liveSession(on: branch, in: project) { return .done(.show(session.id)) }
        let workspace: WorkspaceRequest = await branchExists(branch, in: project)
            ? .existingBranch(name: branch) : .newWorktree(branch: branch, baseRef: nil)
        let params = SessionCreateParams(projectID: project, name: branch, workspace: workspace)
        return .done(.show(try await manager.createSession(params).session.id))
    }

    private func panelProject(of target: PanelTabTarget) async throws -> ProjectID {
        guard let session = await store.session(target.sessionID) else {
            throw ProtocolError(code: .notFound, message: "No such session \(target.sessionID)")
        }
        return session.projectID
    }
}
