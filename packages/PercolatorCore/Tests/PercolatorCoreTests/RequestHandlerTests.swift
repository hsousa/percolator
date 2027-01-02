import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct RequestHandlerTests {
    func handler(_ f: ManagerFixture) -> RequestHandler {
        RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
    }

    @Test func helloReturnsWelcomeWithSnapshot() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let response = await handler(f).handle(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test)))
        guard case let .welcome(welcome) = response else { Issue.record("expected welcome, got \(response)"); return }
        #expect(welcome.hostID == ManagerFixture.host)
        #expect(welcome.daemonVersion == "test")
        #expect(welcome.snapshot.projects == [project])
        #expect(welcome.seq == f.hub.lastSeq)
        #expect(welcome.epoch == f.hub.epoch)
    }

    @Test func helloWithWrongVersionFails() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        // `transport` as DaemonServer stamps it for the local socket.
        let response = await handler(f).handle(.hello(Hello(protocolVersion: 999, clientKind: .test, transport: "local")))
        guard case let .failure(error) = response else { Issue.record("expected failure"); return }
        #expect(error.code == .versionMismatch)
        // The local socket says what runs: nothing here.
        #expect(error.mismatch == VersionMismatch(daemonVersion: "test", protocolVersion: ProtocolVersion.current, runningTerminals: 0, busyAgents: 0, backgroundTasks: 0, minimumPeer: ProtocolVersion.minimumPeer))
    }

    @Test func aRemoteHelloWithTheWrongVersionGetsVersionsOnly() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        // `transport` as DaemonServer stamps it for a remote connection.
        let response = await handler(f).handle(.hello(Hello(protocolVersion: 999, clientKind: .ios, transport: "remote")))
        guard case let .failure(error) = response else { Issue.record("expected failure"); return }
        #expect(error.code == .versionMismatch)
        #expect(error.mismatch == VersionMismatch(daemonVersion: "test", protocolVersion: ProtocolVersion.current, minimumPeer: ProtocolVersion.minimumPeer))
        // A local one is counted.
        let local = await handler(f).handle(.hello(Hello(protocolVersion: 999, clientKind: .test, transport: "local")))
        guard case let .failure(localError) = local else { Issue.record("expected failure"); return }
        #expect(localError.mismatch?.runningTerminals == 0)
        // Fails closed: a hello nobody stamped (or stamped with anything but "local") is not counted.
        for transport in [nil, "", "Local", "unknown"] as [String?] {
            let unstamped = await handler(f).handle(.hello(Hello(protocolVersion: 999, clientKind: .test, transport: transport)))
            guard case let .failure(unstampedError) = unstamped else { Issue.record("expected failure"); return }
            #expect(unstampedError.mismatch == VersionMismatch(daemonVersion: "test", protocolVersion: ProtocolVersion.current, minimumPeer: ProtocolVersion.minimumPeer), "transport \(String(describing: transport))")
        }
    }

    @Test func aDaemonOnAnotherProtocolWelcomesItsOwnVersion() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let next = ProtocolVersion.current + 1
        let gate = VersionGate(daemonVersion: "next", protocolVersion: next)
        let h = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: gate)
        guard case let .failure(error) = await h.handle(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test))) else {
            Issue.record("expected versionMismatch")
            return
        }
        #expect(error.mismatch?.protocolVersion == next)
        guard case let .welcome(welcome) = await h.handle(.hello(Hello(protocolVersion: next, clientKind: .test))) else {
            Issue.record("expected welcome")
            return
        }
        #expect(welcome.protocolVersion == next)
        #expect(welcome.daemonVersion == "next")
    }

    @Test func domainErrorsBecomeFailures() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let missing = SessionCreateParams(projectID: ProjectID(host: ManagerFixture.host, local: "nope"), name: "x", workspace: .root)
        let response = await handler(f).handle(.sessionCreate(missing))
        guard case let .failure(error) = response else { Issue.record("expected failure"); return }
        #expect(error.code == .notFound)
    }

    @Test func agentHistoryAnswersWithAPage() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let response = await handler(f).handle(.agentHistory(AgentHistoryParams(agentID: agent, before: 0, limit: nil)))
        guard case let .history(page) = response else { Issue.record("expected history, got \(response)"); return }
        #expect(page.agentID == agent)
        #expect(page.items.isEmpty)
        #expect(!page.hasMore)

        let missing = await handler(f).handle(.agentHistory(AgentHistoryParams(agentID: AgentID(host: ManagerFixture.host, local: "nope"), before: 0, limit: nil)))
        guard case let .failure(error) = missing else { Issue.record("expected failure"); return }
        #expect(error.code == .notFound)
    }

    @Test func historySearchAnswersHits() async throws {
        let f = try await ManagerFixture.make(recordConversations: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        await f.agents.conversations.start { _, _ in }
        f.agents.hub.publish(.userMessage(UserMessage(id: "u", text: "a needle", parentToolUseID: nil)), for: agent)
        f.agents.conversations.recorder.finish(agent)
        let response = await handler(f).handle(.historySearch(HistorySearchParams(query: "needle", sessionID: session.id)))
        guard case let .historySearch(results) = response else { Issue.record("expected results, got \(response)"); return }
        #expect(results.hits.map(\.agentID) == [agent])
    }

    @Test func sessionCreateAnswersSessionCreatedWithoutAPromptError() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let h = handler(f)
        guard case let .project(project) = await h.handle(.projectAdd(ProjectAddParams(path: f.repo.path))) else {
            Issue.record("expected project"); return
        }
        let response = await h.handle(.sessionCreate(SessionCreateParams(projectID: project.id, name: "main", workspace: .root)))
        guard case let .sessionCreated(created) = response else { Issue.record("expected sessionCreated, got \(response)"); return }
        #expect(created.promptError == nil)
        #expect(created.session.name == "main")
    }

    @Test func sessionRenameAnswersTheRenamedSession() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let h = handler(f)
        let session = try await f.rootSession(named: "before")
        guard case let .session(renamed) = await h.handle(.sessionRename(SessionRenameParams(sessionID: session.id, name: "after"))) else {
            Issue.record("expected session"); return
        }
        #expect(renamed.name == "after")
        guard case let .failure(error) = await h.handle(.sessionRename(SessionRenameParams(sessionID: session.id))) else {
            Issue.record("expected failure"); return
        }
        #expect(error.code == .invalidRequest)
    }

    @Test func sessionRunSetupReachesTheManager() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession(named: "main")
        guard case let .failure(error) = await handler(f).handle(.sessionRunSetup(SessionTarget(sessionID: session.id))) else {
            Issue.record("expected failure"); return
        }
        #expect(error.code == .invalidRequest)
    }

    @Test func projectBranchesAnswersBranches() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let h = handler(f)
        guard case let .project(project) = await h.handle(.projectAdd(ProjectAddParams(path: f.repo.path))) else {
            Issue.record("expected project"); return
        }
        guard case let .branches(answer) = await h.handle(.projectBranches(ProjectBranchesParams(projectID: project.id))) else {
            Issue.record("expected branches"); return
        }
        #expect(answer == ProjectBranches(branches: [BranchInfo(name: "main", checkedOutIn: f.repo.path)], defaultBase: "main"))
    }

    @Test func sessionCreateOnAnExistingBranchAndItsPreviewAgree() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        _ = try await Git().run(["branch", "feature/b"], in: f.repo)
        let h = handler(f)
        guard case let .project(project) = await h.handle(.projectAdd(ProjectAddParams(path: f.repo.path))) else {
            Issue.record("expected project"); return
        }
        let workspace = WorkspaceRequest.existingBranch(name: "feature/b")
        guard case let .workspacePreview(preview) = await h.handle(
            .sessionPreviewWorkspace(SessionPreviewParams(projectID: project.id, name: "n", workspace: workspace))
        ) else { Issue.record("expected workspacePreview"); return }
        #expect(preview == WorkspacePreview(kind: .worktree, branch: "feature/b", directoryName: "feature-b"))
        guard case let .sessionCreated(created) = await h.handle(
            .sessionCreate(SessionCreateParams(projectID: project.id, name: "n", workspace: workspace))
        ) else { Issue.record("expected sessionCreated"); return }
        guard case let .worktree(path, branch, baseRef, owned) = created.session.workspace else { Issue.record("expected a worktree"); return }
        #expect(URL(fileURLWithPath: path).lastPathComponent == "feature-b")
        #expect(branch == "feature/b")
        #expect(baseRef == nil)
        #expect(owned)
    }

    @Test func sessionCreateAnswersAPromptErrorAndKeepsTheSession() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try ManagerFixture.writeConfig(paths: f.paths, fake: f.fake, claudeHome: f.claudeHome, binaryPath: try f.unrunnableBinary())
        let h = handler(f)
        guard case let .project(project) = await h.handle(.projectAdd(ProjectAddParams(path: f.repo.path))) else {
            Issue.record("expected project"); return
        }
        let response = await h.handle(.sessionCreate(SessionCreateParams(projectID: project.id, name: "", workspace: .root, prompt: "go")))
        guard case let .sessionCreated(created) = response else { Issue.record("expected sessionCreated, got \(response)"); return }
        #expect(created.promptError?.code == .launchFailed)
        #expect(created.session.name == "go")
        #expect(await f.store.session(created.session.id) != nil)
    }

    @Test func layoutApplyReturnsTheUpdatedSession() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let h = handler(f)
        guard case let .project(project) = await h.handle(.projectAdd(ProjectAddParams(path: f.repo.path))),
              case let .sessionCreated(sessionCreated) = await h.handle(.sessionCreate(SessionCreateParams(projectID: project.id, name: "main", workspace: .root))), case let session = sessionCreated.session else {
            Issue.record("expected project and session"); return
        }
        guard case let .session(updated) = await h.handle(.layoutApply(LayoutApplyParams(sessionID: session.id, op: .openTab(.diff, in: .main, at: nil)))) else {
            Issue.record("expected session"); return
        }
        #expect(updated.layout?.main.last == .diff)
    }

    @Test func layoutApplyTakesABatch() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let h = handler(f)
        guard case let .project(project) = await h.handle(.projectAdd(ProjectAddParams(path: f.repo.path))),
              case let .sessionCreated(sessionCreated) = await h.handle(.sessionCreate(SessionCreateParams(projectID: project.id, name: "main", workspace: .root))), case let session = sessionCreated.session else {
            Issue.record("expected project and session"); return
        }
        let ops: [LayoutOp] = [.openTab(.diff, in: .main, at: nil), .setCollapsed(.side, false)]
        guard case let .session(updated) = await h.handle(.layoutApply(LayoutApplyParams(sessionID: session.id, ops: ops))) else {
            Issue.record("expected session"); return
        }
        #expect(updated.layout?.main.last == .diff)
        #expect(updated.layout?.sideCollapsed == false)
    }

    @Test func layoutApplyWithNoOpsOrTooManyIsInvalid() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let h = handler(f)
        guard case let .project(project) = await h.handle(.projectAdd(ProjectAddParams(path: f.repo.path))),
              case let .sessionCreated(sessionCreated) = await h.handle(.sessionCreate(SessionCreateParams(projectID: project.id, name: "main", workspace: .root))), case let session = sessionCreated.session else {
            Issue.record("expected project and session"); return
        }
        for ops in [[], Array(repeating: LayoutOp.setCollapsed(.side, true), count: LayoutApplyParams.maxOps + 1)] {
            guard case let .failure(error) = await h.handle(.layoutApply(LayoutApplyParams(sessionID: session.id, ops: ops))) else {
                Issue.record("expected failure"); return
            }
            #expect(error.code == .invalidRequest)
        }
        #expect(await f.store.session(session.id)?.layout == session.layout)
    }

    @Test func layoutApplyBatchWithOneBadOpChangesNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let h = handler(f)
        guard case let .project(project) = await h.handle(.projectAdd(ProjectAddParams(path: f.repo.path))),
              case let .sessionCreated(sessionCreated) = await h.handle(.sessionCreate(SessionCreateParams(projectID: project.id, name: "main", workspace: .root))), case let session = sessionCreated.session else {
            Issue.record("expected project and session"); return
        }
        let ghost = TerminalID(host: ManagerFixture.host, local: "ghost")
        let ops: [LayoutOp] = [.openTab(.diff, in: .main, at: nil), .openTab(.terminal(ghost), in: .bottom, at: nil)]
        guard case .failure = await h.handle(.layoutApply(LayoutApplyParams(sessionID: session.id, ops: ops))) else {
            Issue.record("expected failure"); return
        }
        #expect(await f.store.session(session.id)?.layout == session.layout)
    }

    @Test func layoutApplyForAnUnknownSessionIsNotFound() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let missing = SessionID(host: ManagerFixture.host, local: "nope")
        let response = await handler(f).handle(.layoutApply(LayoutApplyParams(sessionID: missing, op: .closeTab(.diff))))
        guard case let .failure(error) = response else { Issue.record("expected failure"); return }
        #expect(error.code == .notFound)
    }

    @Test func layoutApplyOnAnArchivedSessionIsRefusedAndLeavesTheLayoutAlone() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let h = handler(f)
        guard case let .project(project) = await h.handle(.projectAdd(ProjectAddParams(path: f.repo.path))),
              case let .sessionCreated(sessionCreated) = await h.handle(.sessionCreate(SessionCreateParams(projectID: project.id, name: "main", workspace: .root))), case let session = sessionCreated.session,
              case let .session(archived) = await h.handle(.sessionArchive(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))) else {
            Issue.record("expected project, session and archive"); return
        }
        let response = await h.handle(.layoutApply(LayoutApplyParams(sessionID: session.id, op: .openTab(.diff, in: .main, at: nil))))
        guard case let .failure(error) = response else { Issue.record("expected failure"); return }
        #expect(error.code == .invalidRequest)
        #expect(await f.store.session(session.id)?.layout == archived.layout)
    }

    @Test func routesProjectAndSessionRequests() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let h = handler(f)
        guard case let .project(project) = await h.handle(.projectAdd(ProjectAddParams(path: f.repo.path))) else {
            Issue.record("expected project"); return
        }
        guard case let .sessionCreated(sessionCreated) = await h.handle(.sessionCreate(SessionCreateParams(projectID: project.id, name: "main", workspace: .root))), case let session = sessionCreated.session else {
            Issue.record("expected session"); return
        }
        guard case let .session(archived) = await h.handle(.sessionArchive(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))) else {
            Issue.record("expected session"); return
        }
        #expect(archived.status == .archived)
    }

    @Test(.timeLimit(.minutes(1)))
    func routesAgentRequests() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let h = handler(f)
        try f.fake.enqueue(FakeLine.textTurn(reply: "ok"))
        #expect(await h.handle(.agentPrompt(AgentPromptParams(agentID: agent, text: "hi"))) == .accepted)
        #expect(await h.handle(.agentInterrupt(AgentTarget(agentID: agent))) == .accepted)
        guard case let .failure(noRequest) = await h.handle(.agentRespond(AgentRespondParams(agentID: agent, requestID: "nope", decision: .allow))) else {
            Issue.record("expected failure"); return
        }
        #expect(noRequest.code == .notFound)
        guard case let .failure(noAgent) = await h.handle(.agentInterrupt(AgentTarget(agentID: AgentID(host: ManagerFixture.host, local: "nope")))) else {
            Issue.record("expected failure"); return
        }
        #expect(noAgent.code == .notFound)
        await f.agents.stop([agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func routesTerminalRequests() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let h = handler(f)
        var events = f.hub.subscribe().makeAsyncIterator()
        guard case let .terminal(info) = await h.handle(.terminalOpen(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24))) else {
            Issue.record("expected terminal"); return
        }
        var published = false
        while let event = await events.next() {
            if case let .sessionUpserted(upserted) = event.event, upserted.terminals.contains(where: { $0.id == info.id }) { published = true; break }
        }
        #expect(published)
        #expect(await h.handle(.terminalResize(TerminalResizeParams(terminalID: info.id, cols: 100, rows: 40))) == .accepted)
        guard case let .failure(subscribe) = await h.handle(.terminalSubscribe(TerminalSubscribeParams(terminalID: info.id, streamID: 1))) else {
            Issue.record("expected failure"); return
        }
        #expect(subscribe.code == .invalidRequest)
        guard case .failure = await h.handle(.terminalUnsubscribe(TerminalTarget(terminalID: info.id))) else { Issue.record("expected failure"); return }
        #expect(await h.handle(.terminalClose(TerminalTarget(terminalID: info.id))) == .accepted)
        guard case let .failure(gone) = await h.handle(.terminalClose(TerminalTarget(terminalID: info.id))) else {
            Issue.record("expected failure"); return
        }
        #expect(gone.code == .notFound)
    }

    /// `terminal.theme` (#1385): kept for the session's mirrors; an unknown session is `notFound`.
    @Test func routesTerminalTheme() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let h = handler(f)
        #expect(await h.handle(.terminalTheme(TerminalThemeParams(sessionID: session.id, scheme: .light))) == .accepted)
        #expect(await f.terminals.themeForTesting(session.id)?.scheme == .light)
        guard case let .failure(error) = await h.handle(.terminalTheme(TerminalThemeParams(sessionID: SessionID(host: session.id.host), scheme: .dark))) else {
            Issue.record("expected failure"); return
        }
        #expect(error.code == .notFound)
    }

    @Test(.timeLimit(.minutes(1)))
    func terminalOpenOnAnArchivedSessionFails() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let h = handler(f)
        _ = await h.handle(.sessionArchive(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false)))
        guard case let .failure(error) = await h.handle(.terminalOpen(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24))) else {
            Issue.record("expected failure"); return
        }
        #expect(error.code == .invalidRequest)
    }

    @Test func hostBrowseListsTheRepoParentAndFlagsTheProject() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let response = await handler(f).handle(.hostBrowse(HostBrowseParams(path: f.repo.deletingLastPathComponent().path)))
        guard case let .hostDirectory(directory) = response else {
            Issue.record("unexpected \(response)")
            return
        }
        #expect(directory.entries.first { $0.name == f.repo.lastPathComponent }?.projectID == project.id)
    }

    @Test func hostBrowseWithoutAPathOpensTheRecentProjectsParent() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        _ = try await f.rootSession()
        let response = await handler(f).handle(.hostBrowse(HostBrowseParams()))
        guard case let .hostDirectory(directory) = response else {
            Issue.record("unexpected \(response)")
            return
        }
        #expect(directory.path == f.repo.deletingLastPathComponent().path)
    }

    /// #1725: a project of the chosen space beats one used later in another; a space without projects, and one that is
    /// gone, open beside the one used last anywhere.
    @Test func hostBrowseWithoutAPathOpensBesideTheSpacesRecentProject() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let spaces = (work: SpaceID(host: ManagerFixture.host, local: "work"), empty: SpaceID(host: ManagerFixture.host, local: "empty"))
        _ = try await f.manager.applySidebar(SidebarApplyParams(ops: [
            // First, so the repo below (added to no space in particular) is in none of the others.
            .createSpace(SpaceID(host: ManagerFixture.host, local: "main"), name: "Main", icon: .letter, color: .blue, index: 0),
            .createSpace(spaces.work, name: "Work", icon: .letter, color: .blue, index: 1),
            .createSpace(spaces.empty, name: "Empty", icon: .letter, color: .blue, index: 2),
        ]))
        let work = f.temp.url.appending(path: "work/app")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        _ = try await f.manager.addProject(path: work.path, space: spaces.work)
        _ = try await f.rootSession()
        func opened(_ space: SpaceID?) async -> String? {
            guard case let .hostDirectory(directory) = await handler(f).handle(.hostBrowse(HostBrowseParams(space: space))) else { return nil }
            return directory.path
        }
        let workFolder = work.deletingLastPathComponent().canonicalized.path
        let own = await opened(spaces.work)
        #expect(own == workFolder)
        let any = await opened(nil)
        #expect(await opened(spaces.empty) == any)
        #expect(await opened(SpaceID(host: ManagerFixture.host, local: "gone")) == any)
    }

    /// #544: the daemon's own home, and what this Mac syncs.
    @Test func hostBrowseWarnsAboutHomeAndWhatSyncs() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        guard case let .hostDirectory(home) = await handler(f).handle(.hostBrowse(HostBrowseParams(path: "~"))) else {
            Issue.record("home wasn't listed")
            return
        }
        #expect(home.risk == .home)
        let synced = FolderRisks.syncedHomeFolders()
        for entry in home.entries where ["Desktop", "Documents"].contains(entry.name) {
            #expect(entry.risk == (synced.contains(entry.name) ? .iCloud : nil), "\(entry.name)")
        }
        let params = HostDestinationParams(parent: "~/Library/Mobile Documents/com~apple~CloudDocs", name: "app")
        guard case let .hostDestination(destination) = await handler(f).handle(.hostCheckDestination(params)) else {
            Issue.record("no answer")
            return
        }
        #expect(destination.state == .unchecked && destination.risk == .iCloud)
    }

    @Test func hostCheckDestinationAnswersAndCreatesNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let parent = f.temp.url.appending(path: "later")
        let response = await handler(f).handle(.hostCheckDestination(HostDestinationParams(parent: parent.path, name: "app")))
        guard case let .hostDestination(destination) = response else {
            Issue.record("unexpected \(response)")
            return
        }
        #expect(destination.state == .newFolder && destination.createsParent)
        #expect(!FileManager.default.fileExists(atPath: parent.path))
        guard case let .failure(error) = await handler(f).handle(.hostCheckDestination(HostDestinationParams(parent: "later"))) else {
            Issue.record("a relative path was taken")
            return
        }
        #expect(error.code == .invalidRequest)
    }

    /// #1727: the repositories beside a project, without it.
    @Test func hostRepositoriesLeavesOutWhatIsAProject() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let parent = f.repo.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent.appending(path: "zebra/.git"), withIntermediateDirectories: true)
        func names() async -> [String]? {
            guard case let .hostRepositories(found) = await handler(f).handle(.hostRepositories(HostRepositoriesParams(path: parent.path))) else { return nil }
            return found.names
        }
        #expect(await names()?.contains(f.repo.lastPathComponent) == true)
        _ = try await f.manager.addProject(path: f.repo.path)
        #expect(await names()?.contains(f.repo.lastPathComponent) == false)
        #expect(await names()?.contains("zebra") == true)
        guard case let .failure(error) = await handler(f).handle(.hostRepositories(HostRepositoriesParams(path: "shop"))) else {
            Issue.record("a relative path was taken")
            return
        }
        #expect(error.code == .invalidRequest)
    }

    /// #1728: the repositories used with an agent, without the ones that are projects.
    @Test func hostUsedRepositoriesLeavesOutWhatIsAProject() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let config = f.temp.url.appending(path: "config"), codex = f.temp.url.appending(path: "codex")
        try ConversationStores.claude(config, id: "a", folder: f.repo.path)
        try ConversationStores.rollout(codex, id: "b", folder: f.repo.path, days: 2)
        let handler = RequestHandler(
            manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test,
            storedConversations: {
                { mayRead in
                    [
                        .claude: ClaudeProvider().storedConversations(in: config, mayRead: mayRead),
                        .codex: CodexProvider().storedConversations(in: codex, mayRead: mayRead),
                    ]
                }
            })
        func found() async -> HostUsedRepositories? {
            guard case let .hostUsedRepositories(found) = await handler.handle(.hostUsedRepositories(HostUsedRepositoriesParams())) else { return nil }
            return found
        }
        let before = try #require(await found())
        #expect(before.home == URL(fileURLWithPath: NSHomeDirectory()).canonicalized.path)
        #expect(before.repositories.map(\.path) == [f.repo.canonicalized.path])
        #expect(before.repositories.first?.uses.map(\.provider) == [.codex, .claude])
        _ = try await f.manager.addProject(path: f.repo.path)
        #expect(await found()?.repositories.isEmpty == true)
    }

    /// #1726: the answer, the event and the snapshot all carry the clone; the project is a real one.
    @Test func cloningIsRoutedAndSeenByEveryClient() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        guard case .failure = await handler(f).handle(.projectClone(ProjectCloneParams(url: "a/b", parent: "/"))) else {
            Issue.record("a handler without a cloner cloned")
            return
        }
        let config = f.temp.url.appending(path: "gitconfig")
        try "[url \"file://\(f.repo.path)\"]\n\tinsteadOf = https://git.test/acme/widgets\n".write(to: config, atomically: true, encoding: .utf8)
        let cloner = ProjectCloner(
            options: .daemon(registry: f.registry, testConfig: config), environment: { ["PATH": "/usr/bin:/bin"] },
            addProject: { try await f.manager.addProject(path: $0, space: $1, named: $2) }, publish: { await f.store.setProjectClones($0) })
        let handler = RequestHandler(
            manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test, cloner: cloner)
        let events = f.hub.subscribe()
        let parent = f.temp.url.appending(path: "clones").path
        guard case let .projectClone(clone) = await handler.handle(.projectClone(ProjectCloneParams(url: "https://git.test/acme/widgets", parent: parent))) else {
            Issue.record("no clone")
            return
        }
        let ended = try #require(await cloner.finished(clone.id))
        let projectID = try #require(ended.projectID)
        let project = try #require(await f.store.project(projectID))
        #expect(project.path == clone.path && project.isGitRepository)
        #expect(await f.store.snapshot.projectClones == [ended])
        var seen: [String] = []
        for await event in events {
            if case .projectUpserted = event.event { seen.append("project") }
            if case let .projectClones(clones) = event.event, clones.clones.first?.phase == .finished {
                seen.append("finished")
                break
            }
        }
        #expect(seen.last == "finished" && seen.contains("project"), "the project comes before its clone ends")
        #expect(await handler.handle(.projectCancelClone(ProjectCloneTarget(id: clone.id))) == .accepted)
        #expect(await f.store.projectClones.isEmpty)
    }

    @Test func filesListAndReadAreRoutedToTheFileService() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession().id
        let handler = RequestHandler(
            manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, files: FileService(store: f.store, clock: ManualClock()),
            hostID: ManagerFixture.host, gate: .test
        )
        guard case .fileListing(let listing) = await handler.handle(.filesList(FilePathParams(sessionID: session, path: ""))) else {
            Issue.record("expected entries")
            return
        }
        #expect(listing.entries.contains { $0.name == "README.md" })
        #expect(listing.truncated == nil)
        #expect(await handler.handle(.filesRead(FilePathParams(sessionID: session, path: "README.md"))) == .fileContent(.text("hello\n", truncated: false, size: 6)))
        guard case .failure(let error) = await handler.handle(.filesRead(FilePathParams(sessionID: session, path: "../x"))) else {
            Issue.record("expected a refusal")
            return
        }
        #expect(error.code == .outsideWorkspace)
        guard case .fileSearch(let found) = await handler.handle(.filesSearch(FileSearchParams(sessionID: session, query: "read"))) else {
            Issue.record("expected search results")
            return
        }
        #expect(found.paths == ["README.md"])
        let range = FileRangeParams(sessionID: session, path: "README.md", offset: 1, length: 3)
        guard case .fileChunk(let chunk) = await handler.handle(.filesReadRange(range)) else {
            Issue.record("expected a chunk")
            return
        }
        #expect(chunk.data == Data("ell".utf8))
        #expect(chunk.total == 6)
        // Watches are the server's (connection-scoped), never the handler's.
        guard case .failure = await handler.handle(.filesWatch(FilePathParams(sessionID: session, path: "README.md"))) else {
            Issue.record("expected the handler to refuse a watch")
            return
        }
    }

    @Test func filesRequestsWithoutAFileServiceAreRefused() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = SessionID(host: ManagerFixture.host, local: "s")
        guard case .failure(let error) = await handler(f).handle(.filesList(FilePathParams(sessionID: session, path: ""))) else {
            Issue.record("expected a refusal")
            return
        }
        #expect(error.code == .invalidRequest)
        guard case .failure(let range) = await handler(f).handle(.filesReadRange(FileRangeParams(sessionID: session, path: "a", offset: 0, length: 1))) else {
            Issue.record("expected a refusal")
            return
        }
        #expect(range.code == .invalidRequest)
    }
}
