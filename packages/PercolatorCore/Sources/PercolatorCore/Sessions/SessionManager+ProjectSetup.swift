import Foundation
import os
import PercolatorProtocol

/// A running `project.testSetup`.
struct SetupTestRun {
    let setup: ResolvedWorktreeSetup
    /// The setup chat that asked.
    let agent: AgentID
    let task: Task<ProjectSetupTest, any Error>
    /// Its teardown, once that runs: `task`'s cancellation doesn't reach it.
    var teardown: Task<Void, Never>?
}

/// Setting a project up with an agent (#1383): the chat in the project's workspace, what opens its settings writes, and the
/// throwaway worktree it tests the setup in.
extension SessionManager {
    // MARK: The chat

    /// `project.setUp`: the project's setup chat, started with the daemon's instructions on the project's default agent. One
    /// still open is answered as it is. Two clients asking at once get the same chat.
    public func setUpProject(_ id: ProjectID) async throws -> SessionCreated {
        if let starting = setupStarts[id] { return try await starting.value }
        let task = Task { try await self.startSetupChat(id) }
        setupStarts[id] = task
        defer { setupStarts[id] = nil }
        return try await task.value
    }

    private func startSetupChat(_ id: ProjectID) async throws -> SessionCreated {
        let workspace = try await openProjectWorkspace(id)
        guard let project = await store.project(id) else { throw ProtocolError(code: .notFound, message: "No such project \(id)") }
        guard project.isGitRepository else {
            throw ProtocolError(code: .invalidRequest, message: "\(project.name) isn't a git repository: worktree setup and cleanup rules need one")
        }
        // As it is now: what broke or changed meanwhile goes into the chat (#1731).
        await checkSetup(id)
        let current = await store.project(id) ?? project
        let news = ProjectSetupPrompt.News(current)
        if let open = current.setup?.agentID, workspace.agents.contains(where: { $0.id == open }) {
            if let news, news.key != current.setupRecord?.told { try await tell(news, chat: open, project: current) }
            return SessionCreated(session: workspace, agentID: open)
        }
        // Named before its first turn: its tools find the gate closed from the start.
        let agent = AgentID(host: hostID), before = current.setup
        try await updateSetup(id) { setup, record in
            setup.agentID = agent
            setup.answered = false
            record.told = news?.key
            record.reviewing = news?.change?.id
        }
        do {
            let reason: ProjectSetupPrompt.Reason = news.map { .changed($0) } ?? (current.settings?.isConfigured == true ? .configured : .firstTime)
            let created = try await createAgent(
                AgentCreateParams(sessionID: workspace.id, prompt: ProjectSetupPrompt.text(reason)), addedBy: nil,
                title: ProjectSetupPrompt.title, newID: agent)
            // Without its instructions it is no setup chat: gone, so the next try starts one.
            if let error = created.promptError {
                _ = try? await closeAgent(AgentCloseParams(agentID: agent, force: true))
                throw error
            }
            return created
        } catch {
            try? await updateSetup(id) { setup, record in
                setup.agentID = before?.agentID
                setup.answered = before?.answered ?? false
                record.told = nil
                record.reviewing = nil
            }
            throw error
        }
    }

    /// Sends `news` into the open setup chat. Nothing is saved until the person answers again, whatever they accepted before.
    private func tell(_ news: ProjectSetupPrompt.News, chat: AgentID, project: Project) async throws {
        let before = project.setupRecord
        try await updateSetup(project.id) { setup, record in
            setup.answered = false
            record.told = news.key
            record.reviewing = news.change?.id
        }
        do {
            try await prompt(AgentPromptParams(agentID: chat, text: ProjectSetupPrompt.text(.changed(news))))
        } catch {
            // Untold, so the next try sends it; the gate stays shut.
            try? await updateSetup(project.id) { _, record in
                record.told = before?.told
                record.reviewing = before?.reviewing
            }
            throw error
        }
    }

    /// A queued prompt was taken out before the agent read it: a review is sent again the next time it is asked for (#1731).
    func noteUnread(_ prompt: QueuedPrompt, agent: AgentID) async {
        guard ProjectSetupPrompt.isReview(prompt.text), let project = await store.projects.first(where: { $0.setup?.agentID == agent }) else { return }
        try? await updateSetup(project.id) { _, record in
            record.told = nil
            record.reviewing = nil
        }
    }

    /// `project.dismissSetup`: the Overview offers it no more, on any device.
    public func dismissProjectSetup(_ id: ProjectID) async throws -> Project {
        guard await store.project(id) != nil else { throw ProtocolError(code: .notFound, message: "No such project \(id)") }
        try await updateSetup(id) { setup, _ in setup.dismissed = true }
        guard let project = await store.project(id) else { throw ProtocolError(code: .notFound, message: "No such project \(id)") }
        return project
    }

    func updateSetup(_ id: ProjectID, _ change: @escaping @Sendable (inout ProjectSetup, inout ProjectSetupRecord) -> Void) async throws {
        do {
            try await projectSettings.update(id) {
                var setup = $0.setup ?? ProjectSetup(), record = $0.setupRecord ?? ProjectSetupRecord()
                change(&setup, &record)
                $0.setup = setup
                if $0.setupRecord != nil || record != ProjectSetupRecord() { $0.setupRecord = record }
            }
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't save the project: \(error.localizedDescription)")
        }
    }

    // MARK: Nothing saved before the person answers

    /// The person wrote to `agent` or answered its question: a setup chat may save from here on.
    func notePersonAnswered(_ agent: AgentID) async {
        guard let project = await store.projects.first(where: { $0.setup?.agentID == agent }), project.setup?.answered == false else { return }
        // A review still queued asks again in its own turn: an answer to what came before says nothing about it (#1731).
        if let session = await store.session(containingAgent: agent),
           await agents.queue(of: agent, in: session).items.contains(where: { ProjectSetupPrompt.isReview($0.text) }) { return }
        do {
            try await updateSetup(project.id) { setup, _ in if setup.agentID == agent { setup.answered = true } }
        } catch {
            Self.logger.error("Couldn't open \(project.name, privacy: .public)'s setup chat for saving: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Whether `agent` of `session` is a setup chat the person hasn't answered, or was started by one: an agent it added, or
    /// one of a session it started.
    func awaitsSetupAnswer(_ agent: AgentID, in session: SessionID) async -> Bool {
        let waiting = Set(await store.projects.compactMap { $0.setup?.answered == false ? $0.setup?.agentID : nil })
        guard !waiting.isEmpty, let session = await store.session(session) else { return false }
        var next: AgentID? = agent
        for _ in 0 ... session.ownedAgents.count {
            guard let current = next else { break }
            if waiting.contains(current) { return true }
            next = session.ownedAgents.first { $0.id == current }?.addedBy
        }
        guard let starter = session.parentAgentID else { return false }
        return waiting.contains(starter)
    }

    // MARK: Trust

    func setupCommandIsWithheld(_ id: ProjectID) async -> Bool {
        guard let project = await store.project(id) else { return false }
        return await configs.config(for: project).worktreeSetup.commandAwaitsTrust
    }

    /// The person trusted the commands that waited: the setup chat, while open, hears it and can offer its test.
    func noteSetupTrusted(_ id: ProjectID) async {
        guard let project = await store.project(id), let agent = project.setup?.agentID, let workspace = project.workspaceSessionID,
              await store.session(workspace)?.agents.contains(where: { $0.id == agent }) == true,
              await !setupCommandIsWithheld(id) else { return }
        await enqueuePlanEvent(ChildEvent(childName: project.name, kind: .setupTrusted, agent: agent), for: workspace)
    }

    // MARK: The test

    /// `project.testSetup` (the setup chat's tool): the project's setup in a worktree of its own, made for this and removed
    /// whatever happens. Never a session. A second call for the same setup gets the running test's answer; one for a changed
    /// setup replaces it. Refused while a command waits for trust.
    func testProjectSetup(session: SessionID, agent: AgentID) async throws -> ProjectSetupTest {
        while true {
            guard let project = await store.projects.first(where: { $0.workspaceSessionID == session }), project.setup?.agentID == agent else {
                throw ProtocolError(code: .permissionDenied, message: "Only the project's setup chat tests its setup")
            }
            let setup = await configs.config(for: project).worktreeSetup
            guard !setup.commandAwaitsTrust else {
                throw ProtocolError(
                    code: .personRequired, message: "The project's commands wait for the person's trust: ask them to review them first")
            }
            guard setup.command != nil || !setup.copy.isEmpty || !setup.link.isEmpty else {
                throw ProtocolError(code: .invalidRequest, message: "\(project.name) has no worktree setup to test")
            }
            if let running = setupTests[project.id] {
                if running.setup == setup, !running.task.isCancelled { return try await running.task.value }
                running.task.cancel()
                _ = await running.task.result
                continue
            }
            guard !shuttingDown, beginProjectCreate(project.id) else {
                throw ProtocolError(code: .invalidRequest, message: "\(project.name) is being removed, or Percolator is stopping")
            }
            let task = Task {
                // In the task: whoever waits for it finds the project free.
                defer {
                    self.setupTests[project.id] = nil
                    self.endProjectCreate(project.id)
                }
                let test = try await self.runSetupTest(setup, project: project)
                // Also when a copy went wrong: that is the copy's trouble, not the command's.
                if test.exitCode == 0, let command = setup.command { await self.checkSetup(project.id, outcome: .worked(command)) }
                return test
            }
            setupTests[project.id] = SetupTestRun(setup: setup, agent: agent, task: task)
            return try await task.value
        }
    }

    /// Stops `project`'s test and waits until its worktree is gone.
    func cancelSetupTest(of project: ProjectID) async {
        guard let run = setupTests[project] else { return }
        run.task.cancel()
        _ = await run.task.result
    }

    /// The setup chat was stopped or closed: its test ends with it. Not waited for.
    func stopSetupTest(askedBy agent: AgentID) {
        for run in setupTests.values where run.agent == agent { run.task.cancel() }
    }

    private func runSetupTest(_ setup: ResolvedWorktreeSetup, project: Project) async throws -> ProjectSetupTest {
        let repository = URL(fileURLWithPath: project.path, isDirectory: true)
        let checkout = paths.setupTestsRoot.appending(path: UUID().uuidString.lowercased(), directoryHint: .isDirectory)
        let result: Result<ProjectSetupTest, any Error>
        do {
            let base = await newWorktreeBase(config: configs.config(for: project), repository: repository)
            try await worktrees.addDetached(repository: repository, path: checkout, commit: worktrees.resolveCommit(base, repository: repository))
            result = .success(try await trySetup(setup, in: checkout, project: project))
        } catch let error as GitError {
            result = .failure(ProtocolError(code: .gitFailed, message: error.description))
        } catch is CancellationError {
            result = .failure(ProtocolError(code: .invalidRequest, message: "The test was stopped"))
        } catch {
            result = .failure(error)
        }
        // A task of its own: this one may be cancelled, and then no git would run.
        await Task {
            // Nothing new starts while the daemon stops; one that runs then is stopped (`beginShutdown`).
            if !self.shuttingDown {
                let teardown = Task { await self.runWorktreeTeardown(self.setupTestSession(project, checkout: checkout), project: project) }
                self.setupTests[project.id]?.teardown = teardown
                await teardown.value
            }
            _ = await self.removeOwnCheckout(checkout, label: "setup-test", subject: "Tested \(project.name)'s setup", project: project)
        }.value
        return try result.get()
    }

    private func trySetup(_ setup: ResolvedWorktreeSetup, in checkout: URL, project: Project) async throws -> ProjectSetupTest {
        let repository = URL(fileURLWithPath: project.path, isDirectory: true)
        let session = setupTestSession(project, checkout: checkout)
        var problems: [String] = [], copied: [String] = []
        for glob in setup.copy where WorktreeSetupFiles.refusal(of: glob) == nil {
            let files = try await worktrees.ignoredFiles(repository: repository, globs: [glob])
            if files.isEmpty { problems.append("Nothing copied for \(glob): no file git ignores in the project folder matches it") }
            copied += files.filter { !copied.contains($0) }.prefix(ProjectSetupTest.maxCopied)
        }
        problems += await copyAndLink(setup, session: session, project: project)
        let wanted = Array(copied.prefix(ProjectSetupTest.maxCopied))
        let arrived = await BlockingIO.runToCompletion { wanted.filter { FileManager.default.fileExists(atPath: checkout.appending(path: $0).path) } }
        var test = ProjectSetupTest(passed: problems.isEmpty, copied: arrived, problems: problems)
        guard let command = setup.command else { return test }
        var environment = Self.setupEnvironment(session: session, project: project)
        environment["PERCOLATOR_SESSION_ID"] = ""
        let launch = await terminals.hiddenLaunch(command: command, extraEnvironment: environment, session: session, project: project, launch: .agent)
        let started = ContinuousClock.now
        do {
            let run = try await ProcessRunner().run(
                launch.executable, arguments: launch.arguments, currentDirectory: launch.directory, environment: launch.environment, timeout: setupTestTimeout)
            test.exitCode = Int(run.status)
            test.passed = problems.isEmpty && run.status == 0
            test.output = String([run.stdout, run.stderr].filter { !$0.isEmpty }.joined(separator: "\n").suffix(ProjectSetupTest.maxOutput))
        } catch is CommandTimedOut {
            test.timedOut = true
            test.passed = false
        }
        test.seconds = Double((ContinuousClock.now - started).components.seconds)
        return test
    }

    /// The test's worktree as a session, for what is shared with session worktrees. Never stored; its id names no session.
    private func setupTestSession(_ project: Project, checkout: URL) -> Session {
        Session(
            id: SessionID(host: hostID, local: "setup-test"), projectID: project.id, name: "Setup test",
            workspace: .worktree(path: checkout.path, branch: nil, baseRef: nil, owned: false), status: .idle, agents: [],
            createdAt: now(), lastActivityAt: now())
    }

    /// At daemon start, before the trash is swept: worktrees of tests a previous daemon didn't finish go with it.
    func trashLeftSetupTests() async {
        let failures: [String] = await BlockingIO.runToCompletion { [root = paths.setupTestsRoot, worktreeTrash] in
            ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).compactMap { name in
                do {
                    // Not `trashOwned`: the startup sweep claims what nobody owns.
                    _ = try worktreeTrash.trash(root.appending(path: name, directoryHint: .isDirectory), label: "setup-test")
                    return nil
                } catch {
                    return "\(name): \(error)"
                }
            }
        }
        for failure in failures { Self.logger.error("Couldn't remove the setup test \(failure, privacy: .public)") }
    }
}
