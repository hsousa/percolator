import Foundation
import os
import PercolatorProtocol

/// Owns every agent's `AgentRunner`: starts turns with the right launch configuration, keeps sessions in
/// the store in step with what runners report, and stops agents on archive and shutdown.
/// Agent output goes to `hub`; session state goes through `StateStore`, which alone publishes state events.
actor AgentSupervisor {
    typealias EnvironmentProvider = @Sendable () async -> [String: String]

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "agents")

    nonisolated let hub: ConversationHub
    private let store: StateStore
    private let accounts: AccountStore
    private let configs: ProjectConfigs
    private let environment: EnvironmentProvider
    private let now: @Sendable () -> Date
    /// What usage limit timers sleep on (`now` says when a limit resets, this how long that is).
    private let clock: any Clock<Duration>
    private let registry: ProcessGroupRegistry
    /// Where per-project turn logs live; nil records no turn results.
    private let paths: PercolatorPaths?
    private var books: [AgentID: TaskBook] = [:]
    private let conversationIdleTimeout: Duration
    private let transcriptPollInterval: Duration
    private var runners: [AgentID: AgentRunner] = [:]
    /// Agents whose TUI runs in a terminal, mirrored from Claude's transcript into `hub`.
    private var tails: [AgentID: TranscriptTail] = [:]
    /// The latest `startMirroring` call per agent; `stopMirroring`, `forget` or a newer call clears or replaces it, so a
    /// call that suspended meanwhile installs nothing.
    private var mirrorRequests: [AgentID: UUID] = [:]
    private var shuttingDown = false
    /// Per agent: the timer that clears its stored usage limit once the limit resets, with the token that identifies it.
    private var limitTimers: [AgentID: (token: UUID, task: Task<Void, Never>)] = [:]
    /// Test seam: runs before a runner's update is recorded (a runner's `startTurn` waits for `.turnStarted` to be).
    private var beforeRecord: (@Sendable (AgentRunnerUpdate) async -> Void)?

    init(
        store: StateStore, accounts: AccountStore, configs: ProjectConfigs, environment: @escaping EnvironmentProvider,
        now: @escaping @Sendable () -> Date = { Date() }, clock: any Clock<Duration> = ContinuousClock(),
        registry: ProcessGroupRegistry = .shared,
        conversationIdleTimeout: Duration = .seconds(600), transcriptPollInterval: Duration = .milliseconds(300),
        hub: ConversationHub = ConversationHub(), paths: PercolatorPaths? = nil
    ) {
        self.paths = paths
        self.hub = hub
        self.registry = registry
        self.conversationIdleTimeout = conversationIdleTimeout
        self.transcriptPollInterval = transcriptPollInterval
        self.store = store
        self.accounts = accounts
        self.configs = configs
        self.environment = environment
        self.now = now
        self.clock = clock
    }

    /// Sends `text` to `agentID`, launching Claude if needed. Returns once the prompt is written.
    /// `SessionManager.prompt` calls this under the session's operation guard.
    func startTurn(_ text: String, agent agentID: AgentID, in session: Session, project: Project) async throws {
        try ensureRunning()
        guard let agent = session.agents.first(where: { $0.id == agentID }) else {
            throw ProtocolError(code: .notFound, message: "No such agent \(agentID)")
        }
        // Before anything is written: a prompt on a pin to a removed account never records a conversation (which would
        // lock the pin) and never launches under the default account instead.
        let accountOverlay: [String: String]
        do {
            accountOverlay = try await self.accountOverlay(for: session.id)
        } catch let error as ProtocolError where error.code == .accountUnavailable {
            if await runners[agentID]?.isProcessRunning != true {
                await record(.exited(AgentExit(reason: .launchFailed, message: error.message, at: now())), agent: agentID, session: session.id)
            }
            throw error
        }
        let config = await configs.config(for: project)
        let shell = await environment()
        let agentEnvironment = ClaudeLaunch.environment(base: shell, config: config, accountOverlay: accountOverlay)
        let workspace = Self.workspace(of: session, in: project)
        await loadConversation(of: agent, in: session, workspace: workspace, environment: agentEnvironment)

        // A stored ID that isn't a UUID (hand-edited state) is replaced: it must never reach argv or a file path.
        let storedID = agent.claudeSessionID.flatMap { ClaudeLaunch.isValidSessionID($0) ? $0 : nil }
        let claudeSessionID = storedID ?? UUID().uuidString.lowercased()
        if storedID == nil {
            // On disk before Claude starts, so even a crash right after launch knows what to resume.
            try await store.updateSession(session.id) { session in
                guard let index = session.agents.firstIndex(where: { $0.id == agentID }) else { return }
                session.agents[index].claudeSessionID = claudeSessionID
            }
        }
        do {
            // Shutdown may have run during the awaits above; it only stops runners that exist by now, so no
            // runner may be created after this check (nothing suspends between it and `runner(for:in:)`).
            try ensureRunning()
            let launch: AgentRunner.Launcher = {
                guard let binary = ClaudeLaunch.resolveBinary(configured: config.claudeBinaryPath, environment: agentEnvironment) else {
                    throw ProtocolError(code: .launchFailed, message: "Can't find claude; set claude.binaryPath in ~/.percolator/config.json")
                }
                // An ID made just now has no transcript anywhere, so the scan of every project folder would only ever miss.
                let resume = ClaudeTranscripts.find(
                    sessionID: claudeSessionID, workspace: workspace, environment: agentEnvironment, searchAllFolders: storedID != nil
                ) != nil
                return ClaudeLaunch.configuration(
                    binary: binary, claudeSessionID: claudeSessionID, resume: resume, config: config,
                    projectPath: project.path, workspace: workspace, baseEnvironment: shell, accountOverlay: accountOverlay
                )
            }
            // A launch failure is recorded by the runner, through its ordered update queue, before this throws.
            try await runner(for: agentID, in: session).startTurn(text, idleTimeout: .seconds(config.idleTimeoutSeconds), launch: launch)
        } catch {
            if storedID == nil {
                await forgetUnusedSessionID(claudeSessionID, agent: agentID, in: session.id, workspace: workspace, environment: agentEnvironment)
            }
            throw error
        }
    }

    /// Undoes the id a first prompt wrote before launching when that prompt failed and Claude never recorded the
    /// conversation (no transcript): an id on an agent locks the session's account pin
    /// (`SessionManager.setSessionAccount`), and a launch that never ran must not. A stored id is never touched, so a
    /// conversation that exists still resumes.
    private func forgetUnusedSessionID(
        _ claudeSessionID: String, agent agentID: AgentID, in sessionID: SessionID, workspace: URL, environment: [String: String]
    ) async {
        guard ClaudeTranscripts.find(sessionID: claudeSessionID, workspace: workspace, environment: environment) == nil
        else { return }
        do {
            try await store.updateSession(sessionID) { session in
                guard let index = session.agents.firstIndex(where: { $0.id == agentID }),
                      session.agents[index].claudeSessionID == claudeSessionID else { return }
                session.agents[index].claudeSessionID = nil
            }
        } catch {
            Self.logger.error("Couldn't forget an unused Claude session id: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The variables that run `sessionID`'s agents under its pinned account: `[:]` for the default account, and
    /// `accountUnavailable` for a pin to an account that no longer exists.
    func accountOverlay(for sessionID: SessionID) async throws -> [String: String] {
        guard let session = await store.session(sessionID) else {
            throw ProtocolError(code: .notFound, message: "No such session \(sessionID)")
        }
        return try await AccountEnvironment.overlay(for: session.accountID, store: accounts)
    }

    /// The agent environment for reading `sessionID`'s transcripts. A pin to a removed account reads the default
    /// account's: every account's `projects/` is the shared one, so the transcripts are the same.
    private func readingEnvironment(for sessionID: SessionID, config: ResolvedConfig) async -> [String: String] {
        let overlay = (try? await accountOverlay(for: sessionID)) ?? [:]
        return ClaudeLaunch.environment(base: await environment(), config: config, accountOverlay: overlay)
    }

    private func ensureRunning() throws {
        if shuttingDown { throw ProtocolError(code: .internalError, message: "percolatord is shutting down") }
    }

    /// What resumes `agent`'s conversation in Claude's TUI: the binary, resolved like a structured launch, and its arguments.
    func terminalCommand(for agent: Agent, in session: Session, project: Project) async throws -> TerminalProgram {
        guard let claudeID = agent.claudeSessionID, ClaudeLaunch.isValidSessionID(claudeID) else {
            throw ProtocolError(code: .invalidRequest, message: "There's no conversation to resume yet: send a prompt first.")
        }
        let accountOverlay = try await self.accountOverlay(for: session.id)
        let config = await configs.config(for: project)
        let agentEnvironment = ClaudeLaunch.environment(base: await environment(), config: config, accountOverlay: accountOverlay)
        guard let binary = ClaudeLaunch.resolveBinary(configured: config.claudeBinaryPath, environment: agentEnvironment) else {
            throw ProtocolError(code: .launchFailed, message: "Can't find claude; set claude.binaryPath in ~/.percolator/config.json")
        }
        let arguments = ClaudeLaunch.terminalArguments(claudeSessionID: claudeID, config: config, projectPath: project.path)
        return TerminalProgram(executable: binary, arguments: arguments, accountOverlay: accountOverlay)
    }

    func interrupt(_ agentID: AgentID) async throws {
        guard await store.session(containingAgent: agentID) != nil else {
            throw ProtocolError(code: .notFound, message: "No such agent \(agentID)")
        }
        await runners[agentID]?.interrupt()
    }

    func respond(to requestID: String, from agentID: AgentID, with decision: PermissionDecision) async throws {
        guard let runner = runners[agentID] else {
            throw ProtocolError(code: .notFound, message: "No pending request \(requestID)")
        }
        try await runner.respond(to: requestID, with: decision)
    }

    /// Whether any of these agents is in a turn or waiting on a permission request.
    func isBusy(_ agentIDs: [AgentID]) async -> Bool {
        for id in agentIDs where await runners[id]?.isBusy == true { return true }
        return false
    }

    /// Stops these agents' processes and waits for each to exit (archive).
    func stop(_ agentIDs: [AgentID]) async {
        for id in agentIDs {
            await runners[id]?.stop()
        }
    }

    /// Stops every agent without recording anything, so turns in flight stay `running` on disk and the
    /// next start's reconcile marks them interrupted, exactly as after a crash.
    func shutdown() async {
        shuttingDown = true
        // Limits stay stored: the next start clears the ones that reset meanwhile (`restoreLimits`).
        for timer in limitTimers.values { timer.task.cancel() }
        limitTimers.removeAll()
        let all = Array(runners.values)
        let mirrors = Array(tails.values)
        tails.removeAll()
        mirrorRequests.removeAll()
        await withTaskGroup(of: Void.self) { group in
            for runner in all {
                group.addTask { await runner.stop(recordStop: false) }
            }
        }
        // A tail's last read publishes into the hub, which is harmless at shutdown.
        for tail in mirrors { await tail.stop() }
    }

    /// The agent's newest conversation items (rebuilt from Claude's transcript after a restart or an eviction) and every
    /// later event. The cut runs on the caller's executor, not the actor, so a huge conversation doesn't hold up other
    /// agents' prompts and responses.
    nonisolated func subscribe(_ agentID: AgentID) async throws -> (snapshot: ConversationSnapshot, events: AsyncStream<AgentStreamEvent>) {
        let attachment = try await attach(agentID)
        return (attachment.snapshot(), attachment.events)
    }

    /// The page of the agent's conversation just before absolute index `before`; cut off the actor like `subscribe`.
    nonisolated func history(_ agentID: AgentID, before: Int, limit: Int?) async throws -> AgentHistoryPage {
        try await pendingHistory(agentID, before: before, limit: limit).page()
    }

    /// Loads the agent and registers a subscriber, leaving the cut to the caller.
    func attach(_ agentID: AgentID) async throws -> ConversationHub.Attachment {
        try await ensureLoaded(agentID)
        // Nothing suspends between the load above and this, so the snapshot always includes the loaded history.
        return hub.attach(agentID)
    }

    func pendingHistory(_ agentID: AgentID, before: Int, limit: Int?) async throws -> ConversationHub.PendingPage {
        try await ensureLoaded(agentID)
        return hub.pendingPage(agentID, before: before, limit: limit)
    }

    /// Drops the conversations nobody follows: no subscriber, no running process, unused for `conversationIdleTimeout`.
    /// Their next subscribe or history call rebuilds them from the transcript. A process-less agent's runner and task book go too. Returns the agents evicted.
    @discardableResult
    func evictIdleConversations() async -> [AgentID] {
        var evicted: [AgentID] = []
        for agent in hub.idleAgents(idleFor: conversationIdleTimeout) {
            // A mirrored conversation is live (its TUI appends to it) even with nobody following.
            if tails[agent] != nil { continue }
            if await runners[agent]?.isProcessRunning == true { continue }
            // Mirroring may have started during the await above.
            if tails[agent] != nil { continue }
            // Re-checked under the hub lock: a subscribe or turn during the await above keeps the channel.
            if hub.evict(agent, idleFor: conversationIdleTimeout) {
                evicted.append(agent)
                // No process, so the runner and its task book are idle too; both are rebuilt on next use (the book from `TaskLog`).
                // Dropped together so a later runner never holds a different book than the supervisor. No suspension here.
                runners[agent] = nil
                books[agent] = nil
            }
        }
        return evicted
    }

    /// Forgets archived agents: their runners (stopped again, harmlessly) and their conversations, whose followers'
    /// streams end. Call once the archive is committed.
    ///
    /// Archived agents stay readable: `ensureLoaded` doesn't check `.archived`, so a later subscribe or history call
    /// rebuilds the conversation read-only from the transcript and the idle sweep drops it again. That is why an open
    /// `AgentSession` resubscribes after `streamDropped`.
    func forget(_ agentIDs: [AgentID]) async {
        for id in agentIDs {
            limitTimers.removeValue(forKey: id)?.task.cancel()
            mirrorRequests[id] = nil
            await tails.removeValue(forKey: id)?.stop()
            await runners[id]?.stop()
            runners[id] = nil
            books[id] = nil
            hub.remove(id)
        }
    }

    // MARK: Hand-off mirroring

    /// While the agent's TUI runs in a terminal: keeps its conversation current from Claude's transcript, so the rendered
    /// view (read-only meanwhile) follows what happens in the terminal.
    func startMirroring(_ agentID: AgentID, in session: Session, project: Project) async {
        guard !shuttingDown, let agent = session.agents.first(where: { $0.id == agentID }), let claudeID = agent.claudeSessionID else { return }
        let request = UUID()
        mirrorRequests[agentID] = request
        let config = await configs.config(for: project)
        let agentEnvironment = await readingEnvironment(for: session.id, config: config)
        let workspace = Self.workspace(of: session, in: project)
        await loadConversation(of: agent, in: session, workspace: workspace, environment: agentEnvironment)
        // A newer call, `stopMirroring`, `forget` or shutdown during the awaits above wins.
        guard !shuttingDown, mirrorRequests[agentID] == request else { return }
        let hub = hub
        let tail = TranscriptTail(
            locate: { ClaudeTranscripts.find(sessionID: claudeID, workspace: workspace, environment: agentEnvironment) },
            interval: transcriptPollInterval,
            publish: { hub.publish($0, for: agentID) }
        )
        // Swapped in before any await, so whatever runs during the awaits below sees (and can stop) the new tail; a tail
        // stopped before it starts never starts.
        let previous = tails.updateValue(tail, forKey: agentID)
        await previous?.stop()
        await tail.start()
    }

    /// Whether the agent's transcript is mirrored (or a `startMirroring` for it is under way).
    func isMirroring(_ agentID: AgentID) -> Bool {
        tails[agentID] != nil || mirrorRequests[agentID] != nil
    }

    func stopMirroring(_ agentID: AgentID) async {
        mirrorRequests[agentID] = nil
        await tails.removeValue(forKey: agentID)?.stop()
    }

    /// After a TUI session: the one transcript created in the workspace's folder since `since` (a `/clear` or a fork inside
    /// the TUI) that no agent knows yet. nil when there is none, or more than one (a `claude` run by hand there too): the
    /// agent then keeps its conversation rather than adopting someone else's.
    func newerTranscriptID(for agent: Agent, in session: Session, project: Project, since: Date) async -> String? {
        let config = await configs.config(for: project)
        let agentEnvironment = await readingEnvironment(for: session.id, config: config)
        var known: Set<String> = []
        for stored in await store.snapshot.sessions {
            for other in stored.agents {
                known.formUnion(other.previousClaudeSessionIDs)
                if let id = other.claudeSessionID { known.insert(id) }
            }
        }
        let candidates = ClaudeTranscripts.created(
            in: Self.workspace(of: session, in: project), environment: agentEnvironment, since: since, excluding: known
        )
        guard candidates.count <= 1 else {
            Self.logger.notice("\(candidates.count) new transcripts after \(agent.id, privacy: .public)'s hand-off; keeping its conversation")
            return nil
        }
        return candidates.first
    }

    /// Drops the agent's conversation and ends its followers' streams (they resubscribe and rebuild from the transcript the
    /// agent points at now).
    func discardConversation(_ agentID: AgentID) {
        hub.remove(agentID)
    }

    /// Runners alive (for tests).
    var runnerCount: Int { runners.count }

    func conversation(of agentID: AgentID) -> Conversation {
        hub.conversation(agentID)
    }

    func isProcessRunning(_ agentID: AgentID) async -> Bool {
        await runners[agentID]?.isProcessRunning ?? false
    }

    // MARK: Background tasks

    /// The task's own record: unknown agent or task is `notFound`.
    private func taskEntry(_ agentID: AgentID, _ taskID: String) async throws -> TaskBook.Entry {
        guard let session = await store.session(containingAgent: agentID) else {
            throw ProtocolError(code: .notFound, message: "No such agent \(agentID)")
        }
        guard let entry = book(for: agentID, in: session).entry(taskID: taskID) else {
            throw ProtocolError(code: .notFound, message: "No such task \(taskID)")
        }
        return entry
    }

    /// A command's output (`task.output`). A subagent has none: its output is its conversation.
    func taskOutput(_ agentID: AgentID, taskID: String, offset: Int?) async throws -> TaskOutput {
        let entry = try await taskEntry(agentID, taskID)
        guard entry.task.kind == .command else {
            throw ProtocolError(code: .invalidRequest, message: "Task \(taskID) is a subagent: its output is its conversation")
        }
        return await Self.readOutput(path: entry.outputFile, taskID: entry.task.id, offset: offset, running: entry.task.isRunning)
    }

    @concurrent
    private static func readOutput(path: String?, taskID: String, offset: Int?, running: Bool) async -> TaskOutput {
        TaskOutputReader.read(path: path, taskID: taskID, offset: offset, running: running)
    }

    /// Asks Claude to stop the task (`task.stop`). A task that already finished is a no-op; the task becomes `stopped` only
    /// when Claude reports it (`task_updated`).
    func stopTask(_ agentID: AgentID, taskID: String) async throws {
        let entry = try await taskEntry(agentID, taskID)
        guard entry.task.isRunning else { return }
        guard let runner = runners[agentID], await runner.isProcessRunning else {
            throw ProtocolError(code: .invalidRequest, message: "The agent isn't running, so task \(taskID) can't be stopped")
        }
        try await runner.stopTask(entry.task.id)
    }

    // MARK: Internals

    /// Finds the agent and makes sure the hub holds its conversation.
    private func ensureLoaded(_ agentID: AgentID) async throws {
        guard let session = await store.session(containingAgent: agentID), let project = await store.project(session.projectID),
              let agent = session.agents.first(where: { $0.id == agentID }) else {
            throw ProtocolError(code: .notFound, message: "No such agent \(agentID)")
        }
        let config = await configs.config(for: project)
        let agentEnvironment = await readingEnvironment(for: session.id, config: config)
        await loadConversation(of: agent, in: session, workspace: Self.workspace(of: session, in: project), environment: agentEnvironment)
    }

    /// Where `session`'s agents record their turn results; nil without `paths` (nothing is recorded or merged).
    private func turnLog(for session: Session) -> TurnLog? {
        paths.map { TurnLog(directory: $0.projectDirectory(session.projectID).appending(path: "turns", directoryHint: .isDirectory)) }
    }

    private func taskLog(for session: Session) -> TaskLog? {
        paths.map { TaskLog(directory: $0.projectDirectory(session.projectID).appending(path: "tasks", directoryHint: .isDirectory)) }
    }

    /// The agent's task book, loaded from its log on first use (tasks left running by a previous daemon become stopped).
    func book(for agentID: AgentID, in session: Session) -> TaskBook {
        if let book = books[agentID] { return book }
        let book = TaskBook(agent: agentID, log: taskLog(for: session), now: now())
        books[agentID] = book
        return book
    }

    private func runner(for agentID: AgentID, in session: Session) -> AgentRunner {
        if let runner = runners[agentID] { return runner }
        let sessionID = session.id
        let runner = AgentRunner(agentID: agentID, hub: hub, now: now, registry: registry, turnLog: turnLog(for: session), tasks: book(for: agentID, in: session)) { [weak self] update in
            await self?.record(update, agent: agentID, session: sessionID)
        }
        runners[agentID] = runner
        return runner
    }

    private func record(_ update: AgentRunnerUpdate, agent agentID: AgentID, session sessionID: SessionID) async {
        await beforeRecord?(update)
        guard !shuttingDown else { return }
        if update == .authFailed {
            await flagNeedsReauth(pinnedBy: sessionID)
            return
        }
        if case let .limitReached(limit) = update {
            await recordLimit(limit, agent: agentID, session: sessionID)
            return
        }
        let timestamp = now()
        do {
            try await store.updateSession(sessionID) { session in
                guard session.status != .archived, let index = session.agents.firstIndex(where: { $0.id == agentID }) else { return }
                switch update {
                case .turnStarted:
                    session.agents[index].turn = .running
                    session.agents[index].lastExit = nil
                    session.agents[index].limit = nil
                    session.status = Self.status(of: session.agents)
                    session.lastActivityAt = timestamp
                    session.unread = false
                case .waitingForUser:
                    session.agents[index].turn = .waiting
                    session.status = Self.status(of: session.agents)
                case .resumed:
                    guard session.agents[index].turn == .waiting else { return }
                    session.agents[index].turn = .running
                    session.status = Self.status(of: session.agents)
                case .turnEnded:
                    session.agents[index].turn = nil
                    session.status = Self.status(of: session.agents)
                    session.lastActivityAt = timestamp
                    session.unread = true
                case .sessionIdentified(let id):
                    let current = session.agents[index].claudeSessionID
                    guard current != id else { return }
                    if let current { session.agents[index].previousClaudeSessionIDs.append(current) }
                    session.agents[index].claudeSessionID = id
                case .exited(let exit?):
                    session.agents[index].turn = nil
                    session.agents[index].lastExit = exit
                    session.status = Self.status(of: session.agents)
                case .exited(nil):
                    guard session.agents[index].turn != nil else { return }
                    session.agents[index].turn = nil
                    session.status = Self.status(of: session.agents)
                case .authFailed, .limitReached:
                    break
                }
            }
            // A new turn means the limit is gone (Claude would report it again), and so is its timer.
            if update == .turnStarted { limitTimers.removeValue(forKey: agentID)?.task.cancel() }
        } catch {
            Self.logger.error("Couldn't record \(String(describing: update), privacy: .public) for \(agentID, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Usage limits

    /// Keeps the limit on the agent (naming the session's pinned account; nil for the default account) and arms its
    /// reset timer. A limit never changes the session's status or `lastExit`: it is a wait, not a failure. An archived
    /// session gets none.
    private func recordLimit(_ limit: AgentLimit, agent agentID: AgentID, session sessionID: SessionID) async {
        let timestamp = now()
        let stored: Session
        do {
            stored = try await store.updateSession(sessionID) { session in
                guard session.status != .archived, let index = session.agents.firstIndex(where: { $0.id == agentID }) else { return }
                let pin = session.accountID == Account.defaultID ? nil : session.accountID
                session.agents[index].limit = Self.merged(limit, over: session.agents[index].limit, at: timestamp, accountID: pin)
            }
        } catch {
            Self.logger.error("Couldn't record a usage limit for \(agentID, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return
        }
        guard stored.status != .archived else { return }
        armLimitTimer(agent: agentID, session: sessionID, limit: stored.agents.first { $0.id == agentID }?.limit)
    }

    /// What `new` leaves stored over `stored`. One that has already reset clears only a limit of its own kind: an active
    /// stored limit of another kind stays. One without a reset (a 429 result after the rate limit event that said when)
    /// keeps an active stored limit's reset and kind unless it names another kind.
    static func merged(_ new: AgentLimit, over stored: AgentLimit?, at date: Date, accountID: AccountID?) -> AgentLimit? {
        var limit = new
        limit.accountID = accountID
        if new.resetsAt != nil {
            if new.isActive(at: date) { return limit }
            guard let stored, stored.isActive(at: date), stored.kind != new.kind else { return nil }
            return stored
        }
        guard let stored, stored.isActive(at: date), new.kind == .other || new.kind == stored.kind else { return limit }
        limit.kind = stored.kind
        limit.resetsAt = stored.resetsAt
        limit.overageAvailable = new.overageAvailable ?? stored.overageAvailable
        return limit
    }

    /// How long a limit Claude gave no reset time for stays stored (unless the next turn or a restart clears it first).
    static let noResetLifetime: Duration = .seconds(5 * 60 * 60)
    /// How soon a reset timer whose store update failed tries again.
    static let expiryRetryDelay: Duration = .seconds(30)

    /// Replaces the agent's reset timer with one for `limit` (none when it is nil): at its `resetsAt`, or
    /// `noResetLifetime` from now for one without (no `resetsAt` is invented for the wire). `fixed` overrides the delay.
    private func armLimitTimer(agent agentID: AgentID, session sessionID: SessionID, limit: AgentLimit?, after fixed: Duration? = nil) {
        limitTimers.removeValue(forKey: agentID)?.task.cancel()
        guard !shuttingDown, let limit else { return }
        let delay: Duration = fixed ?? limit.resetsAt.map { .seconds(max(0, $0.timeIntervalSince(now()))) } ?? Self.noResetLifetime
        let token = UUID()
        let clock = clock
        let task = Task { [weak self] in
            if delay > .zero {
                do { try await clock.sleep(for: delay) } catch { return }
            }
            await self?.limitTimerFired(token, limit: limit, agent: agentID, session: sessionID)
        }
        limitTimers[agentID] = (token, task)
    }

    private func limitTimerFired(_ token: UUID, limit: AgentLimit, agent agentID: AgentID, session sessionID: SessionID) async {
        guard limitTimers[agentID]?.token == token else { return }
        limitTimers[agentID] = nil
        // A failed update tries again shortly, unless a newer timer was armed meanwhile.
        let cleared = await expireLimit(limit, agent: agentID, session: sessionID)
        if !cleared, limitTimers[agentID] == nil {
            armLimitTimer(agent: agentID, session: sessionID, limit: limit, after: Self.expiryRetryDelay)
        }
    }

    /// Clears the agent's stored limit if it is still `limit` (a newer one stays) and its session isn't archived. False
    /// only when the store update failed for a session that exists (the caller may try again).
    @discardableResult
    func expireLimit(_ limit: AgentLimit, agent agentID: AgentID, session sessionID: SessionID) async -> Bool {
        guard !shuttingDown else { return true }
        do {
            try await store.updateSession(sessionID) { session in
                guard session.status != .archived, let index = session.agents.firstIndex(where: { $0.id == agentID }),
                      session.agents[index].limit == limit else { return }
                session.agents[index].limit = nil
            }
            return true
        } catch StateError.unknownSession {
            return true
        } catch {
            Self.logger.error("Couldn't clear a usage limit for \(agentID, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Cancels the reset timers of these agents of `sessionID` whose stored limit is gone (`SessionManager.setSessionAccount`
    /// cleared it with the pin); a limit stored meanwhile keeps its timer.
    func dropLimitTimers(of agentIDs: [AgentID], in sessionID: SessionID) async {
        let session = await store.session(sessionID)
        for id in agentIDs where session?.agents.first(where: { $0.id == id })?.limit == nil {
            limitTimers.removeValue(forKey: id)?.task.cancel()
        }
    }

    /// At startup: clears stored limits that reset while the daemon was down, and those without a reset time (their age
    /// is unknown), and arms timers for the rest. Archived sessions are left as they are: nothing runs there, and nothing
    /// may change them.
    func restoreLimits() async {
        let timestamp = now()
        for session in await store.snapshot.sessions where session.status != .archived {
            for agent in session.agents {
                guard let limit = agent.limit else { continue }
                if limit.resetsAt != nil, limit.isActive(at: timestamp) {
                    armLimitTimer(agent: agent.id, session: session.id, limit: limit)
                } else {
                    await expireLimit(limit, agent: agent.id, session: session.id)
                }
            }
        }
    }

    /// A session's status from its agents: someone waiting on the person first, then a turn running, then a failed exit
    /// that nothing has superseded, else idle. One agent ending its turn never hides another's running one.
    static func status(of agents: [Agent]) -> SessionStatus {
        if agents.contains(where: { $0.turn == .waiting }) { return .waiting }
        if agents.contains(where: { $0.turn == .running }) { return .running }
        if agents.contains(where: { $0.lastExit != nil }) { return .stopped }
        return .idle
    }

    /// Marks the account `sessionID` is pinned to as needing a new login, and publishes the accounts. The default account
    /// (the person's own `~/.claude` login) and a pin to a removed account have nothing to mark.
    private func flagNeedsReauth(pinnedBy sessionID: SessionID) async {
        guard let id = await store.session(sessionID)?.accountID, id != Account.defaultID,
              let account = await accounts.account(id), !account.needsReauth else { return }
        do {
            _ = try await accounts.update(id) { $0.needsReauth = true }
            let listing = await accounts.listing()
            await store.setAccounts(listing.accounts, revision: listing.revision)
        } catch {
            Self.logger.error("Couldn't flag account \(id, privacy: .public) for a new login: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Seeds the hub with the agent's conversation from Claude's transcript, once until evicted (`evictIdleConversations`).
    /// Rebuilds the conversation from Claude's transcript off the actor (the read and decode can be large), then seeds the hub.
    /// `seed` ignores an agent that already has state, so racing loads can't clobber live events or each other.
    private func loadConversation(of agent: Agent, in session: Session, workspace: URL, environment: [String: String]) async {
        guard !hub.isLoaded(agent.id) else {
            // A turn or subscribe is about to use it: keep eviction away until then.
            hub.touch(agent.id)
            return
        }
        var conversation = await Self.rebuildConversation(
            agent: agent.id, claudeSessionID: agent.claudeSessionID, workspace: workspace, environment: environment, turnLog: turnLog(for: session)
        )
        conversation.tasks = book(for: agent.id, in: session).tasks
        hub.seed(agent.id, with: conversation)
    }

    /// Claude never writes its `result` line to the transcript, so the turn results come from the agent's `TurnLog`.
    @concurrent
    private static func rebuildConversation(
        agent: AgentID, claudeSessionID: String?, workspace: URL, environment: [String: String], turnLog: TurnLog?
    ) async -> Conversation {
        guard let id = claudeSessionID, let url = ClaudeTranscripts.find(sessionID: id, workspace: workspace, environment: environment) else {
            return Conversation()
        }
        return rebuildConversation(transcript: readTail(of: url), turns: turnLog?.read(agent) ?? [])
    }

    /// Folds the transcript lines and puts each recorded turn result (`turns`, oldest first) right after the last item
    /// whose line is no newer than it. A line without a timestamp counts as the previous line's time; results older than
    /// every timed line (a tail-cut transcript, or a conversation before `/clear`) are left out, and results at the same
    /// position keep their order.
    static func rebuildConversation(transcript: Data, turns: [TurnLog.Entry]) -> Conversation {
        var conversation = Conversation()
        var adapter = ClaudeAdapter(mode: .transcript)
        // Per timed line: the item count after it, and the earliest timestamp from it to the end (non-decreasing, so a
        // binary search finds the last line no newer than a result even if Claude's timestamps aren't monotonic).
        var counts: [Int] = []
        var stamps: [Date] = []
        var previous: Date?
        let timed = !turns.isEmpty
        for line in transcript.split(separator: 0x0A) {
            // Without a log (the common case) there is nothing to place, so skip the timestamp parse.
            let (outputs, timestamp) = timed ? adapter.decodeTranscriptLine(Data(line)) : (adapter.decode(Data(line)), nil)
            for case let .event(event) in outputs {
                conversation.apply(event)
            }
            guard timed else { continue }
            guard let stamp = timestamp ?? previous else { continue }
            previous = stamp
            counts.append(conversation.items.count)
            stamps.append(stamp)
        }
        // A transcript has no `system/init`, so the composer's model/mode/effort come from its prompt and reply lines.
        if conversation.info == nil { conversation.info = adapter.transcriptSessionInfo }
        guard !stamps.isEmpty else { return conversation }
        // Assumes Claude never appends a line with an older timestamp after a later prompt: lines copied in on resume or
        // compaction would pull a result forward to before them. The rule follows the plan.
        var earliest = stamps
        for index in earliest.indices.dropLast().reversed() {
            earliest[index] = min(earliest[index], earliest[index + 1])
        }
        var insertions: [(position: Int, result: TurnResult)] = []
        for entry in turns {
            // The number of lines whose suffix minimum is <= the result's time; the last of them is the line it follows.
            var low = 0, high = earliest.count
            while low < high {
                let middle = (low + high) / 2
                if earliest[middle] <= entry.at { low = middle + 1 } else { high = middle }
            }
            guard low > 0 else { continue }
            insertions.append((counts[low - 1], entry.result))
        }
        // Back to front so earlier positions stay valid; at one position, the later result goes in first.
        for insertion in insertions.enumerated().sorted(by: { ($0.element.position, $0.offset) > ($1.element.position, $1.offset) }) {
            conversation.items.insert(.turnResult(insertion.element.result), at: insertion.element.position)
        }
        return conversation
    }

    /// Transcripts bigger than this are read from the end; older history is left out of the rebuilt view.
    static let transcriptReadLimit = 32 * 1024 * 1024

    /// The whole lines within the last `limit` bytes of `url` (all of it when it fits): never a fragment of a line cut at
    /// the start, and a line that starts exactly at the cut is kept.
    static func readTail(of url: URL, limit: Int = transcriptReadLimit) -> Data {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return Data() }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return Data() }
        guard size > UInt64(limit) else {
            guard (try? handle.seek(toOffset: 0)) != nil, let data = try? handle.readToEnd() else { return Data() }
            return data
        }
        // One byte before the cut: if it is a newline, the line at the cut is whole.
        guard (try? handle.seek(toOffset: size - UInt64(limit) - 1)) != nil, let data = try? handle.readToEnd(),
              let newline = data.firstIndex(of: 0x0A) else { return Data() }
        return Data(data[data.index(after: newline)...])
    }

    static func workspace(of session: Session, in project: Project) -> URL {
        switch session.workspace {
        case .root: URL(fileURLWithPath: project.path, isDirectory: true)
        case let .worktree(path, _, _, _): URL(fileURLWithPath: path, isDirectory: true)
        }
    }
}

extension AgentSupervisor: ConversationSubscribing {}

extension AgentSupervisor {
    var bookCountForTesting: Int { books.count }
    var runnerCountForTesting: Int { runners.count }
    func taskBookForTesting(_ agentID: AgentID, in session: Session) -> TaskBook { book(for: agentID, in: session) }
    func setBeforeRecordForTesting(_ hook: (@Sendable (AgentRunnerUpdate) async -> Void)?) { beforeRecord = hook }
    func recordForTesting(_ update: AgentRunnerUpdate, agent agentID: AgentID, session sessionID: SessionID) async {
        await record(update, agent: agentID, session: sessionID)
    }
    /// Usage limit timers armed (for tests).
    var limitTimerCount: Int { limitTimers.count }
}
