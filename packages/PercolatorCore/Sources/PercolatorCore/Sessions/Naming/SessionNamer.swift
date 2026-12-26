import Foundation
import os
import PercolatorProtocol

/// Whether the daemon executable names prompt-first sessions (builds a `SessionNamer`). Always on in Release; a DEBUG
/// daemon turns it off with `PERCOLATOR_AUTONAME=0`, so UI-test daemons start no naming one-shot unless a suite that
/// tests naming leaves it on (any other value, or none, keeps it on). The variable is ignored in Release.
public enum AutoNameSwitch {
    public static func isEnabled(environment: [String: String] = ProcessInfo.processInfo.environment, debug: Bool = PercolatorHome.isDebugBuild) -> Bool {
        guard debug else { return true }
        return environment["PERCOLATOR_AUTONAME"] != "0"
    }
}

/// Names sessions created from their first prompt (spec §2): one background task per session, which resolves a matched
/// reference's title (a configured resolver, or `gh` for the built-in `#N`, #612), asks the generator for a title and
/// branch, and applies them through `SessionManager.applyGeneratedName` (only while the session still waits for its
/// name, so the person's own rename or an archive always wins). No generated name falls back to a title from the
/// session's branch (#612, no model call), else the placeholder stays, silently; whatever happens, the task ends by
/// clearing `namePending`. A prompt with nothing to name from arms the session's re-title marker instead (#303), and
/// `retitle` names it again after a turn, sharing the session's one task slot. `shutdown` cancels every task (the
/// one-shot's process is killed) and nothing starts after it.
actor SessionNamer: SessionNaming {
    /// How many times a rename that found the session busy (another operation holding its guard) is tried again; past
    /// that the name is dropped (a branch rename gets one more round without the branch first).
    static let defaultBusyRetries = 50
    static let defaultBusyRetryDelay: Duration = .milliseconds(100)
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "naming")

    private let manager: SessionManager
    private let generator: any NameGenerating
    private let resolver: any ReferenceResolving
    private let busyRetries: Int
    private let busyRetryDelay: Duration
    /// Test seam: sees every rename the namer tries, before it is tried.
    private let onAttempt: (@Sendable (SessionRenameParams) async -> Void)?
    private var tasks: [SessionID: (token: UUID, task: Task<Void, Never>)] = [:]
    /// Agents being named (#1621), apart from their session's slot.
    private var agentTasks: [AgentID: (token: UUID, task: Task<Void, Never>)] = [:]
    /// A turn end that found the session's slot taken (#582): its re-title runs once the slot frees.
    private var retitlesWanted: [SessionID: AgentID] = [:]
    private var stopped = false

    init(
        manager: SessionManager, generator: any NameGenerating, resolver: any ReferenceResolving,
        busyRetries: Int = defaultBusyRetries, busyRetryDelay: Duration = defaultBusyRetryDelay,
        onAttempt: (@Sendable (SessionRenameParams) async -> Void)? = nil
    ) {
        self.manager = manager
        self.generator = generator
        self.resolver = resolver
        self.busyRetries = max(busyRetries, 0)
        self.busyRetryDelay = busyRetryDelay
        self.onAttempt = onAttempt
    }

    /// Returns at once; the naming runs in a task of its own. A second start for the same session replaces the first.
    func start(session: SessionID, prompt: String, match: ReferenceMatch?, renameBranch: Bool) {
        guard !stopped else { return }
        tasks[session]?.task.cancel()
        let token = UUID()
        tasks[session] = (token, Task {
            if await !self.name(session, prompt: prompt, match: match, renameBranch: renameBranch) {
                await self.applyBranchFallback(session, prompt: prompt) { [manager] in try await manager.applyGeneratedName($0) }
            }
            await self.finished(session, token: token)
        })
    }

    /// Cancels the session's naming (the person renamed or archived it; a one-shot in flight is killed); its task still
    /// clears `namePending` on the way out.
    func cancel(session: SessionID) {
        retitlesWanted[session] = nil
        tasks[session]?.task.cancel()
    }

    /// Cancels every naming (killing a one-shot in flight) and waits for them; nothing starts afterwards. Each cancelled
    /// task still clears its session's `namePending` on the way out; a daemon that dies instead leaves it for the next
    /// start's `reconcile`.
    func shutdown() async {
        stopped = true
        let running = tasks.values.map(\.task) + agentTasks.values.map(\.task)
        for task in running { task.cancel() }
        for task in running { await task.value }
    }

    /// Waits for every naming started so far (tests).
    func waitForIdle() async {
        while let task = tasks.values.first?.task ?? agentTasks.values.first?.task { await task.value }
    }

    /// The task's last step: a replaced task leaves `namePending` to its replacement; otherwise (shutdown included) it is
    /// cleared, a no-op when the rename already did.
    private func finished(_ session: SessionID, token: UUID) async {
        guard tasks[session]?.token == token else { return }
        await manager.clearNamePending(session)
        if tasks[session]?.token == token { freeSlot(session) }
    }

    /// The session's task is over: a re-title wanted meanwhile starts now (its own checks decide whether it still runs).
    private func freeSlot(_ session: SessionID) {
        tasks[session] = nil
        if let agent = retitlesWanted.removeValue(forKey: session) { retitle(session: session, agent: agent) }
    }

    /// False when no name was generated (or none could be) and nothing else will name the session: the caller then tries
    /// the branch fallback. True once a name was applied (or tried), the re-title armed, or the naming cancelled.
    private func name(_ session: SessionID, prompt: String, match: ReferenceMatch?, renameBranch: Bool) async -> Bool {
        guard let context = await manager.namingContext(for: session) else { return true }
        // A limit in force would only fail the one-shot (and spend nothing useful): only the on-device model (no account)
        // is still tried; without it the placeholder stays.
        var models = context.autoName.models
        if context.limited {
            models = models.filter(OnDeviceNameGenerator.handles)
            guard !models.isEmpty else {
                Self.logger.info("\(session, privacy: .public)'s agent is limited; no naming one-shot")
                return false
            }
        }
        let text = NameNormalizer.withoutAttachmentTokens(prompt)
        // With a reference, what is named is the prompt with the reference and a leading command removed.
        var task: String? = match.map { NameNormalizer.withoutLeadingCommand($0.remainder) } ?? text
        if task?.isEmpty == true { task = nil }
        // What the session is about, for the answer check: the task, or what a lookup found (never the instructions).
        var subject = task ?? ""
        // `/ptr:issue 596. Proceed…` (#835), `implement #50. Then…`: the words around the issue say how to work, not what.
        let instructions = NameNormalizer.commandInstructions(prompt: prompt, match: match)
        var resolved = false
        if let match, let resolve = match.reference.resolve, !resolve.isEmpty, !Task.isCancelled,
           let title = await resolver.resolve(resolve, id: match.id, in: context.directory) {
            task = title
            subject = title
            resolved = true
        } else if let match, match.reference == ResolvedAutoName.builtInReference,
                  instructions != nil || (task.map(NameNormalizer.isBareReference) ?? true),
                  !Task.isCancelled, let issue = await resolver.resolveIssue(match.id, in: context.directory) {
            // The built-in `#N` (#612) as the prompt's whole subject (`/ptr:issue 596`, `#596`, or a command's argument
            // followed by instructions): the issue says what the work is, not the command or the agent's first steps. A
            // prompt with words of its own is named from them, so an incidental `#2` never pulls in an unrelated issue.
            task = NamingPrompt.issueTask(label: match.label, issue: issue, instructions: instructions)
            subject = issue.title + "\n" + issue.body
            resolved = true
        }
        guard !Task.isCancelled else { return true }
        // A command with no arguments is the work itself (#1344): titled now from what it says about itself, since its
        // first turn (a release, say) can run for an hour.
        let command = match == nil ? NameNormalizer.slashCommand(text).flatMap { $0.arguments.isEmpty ? $0.name : nil } : nil
        // A thin prompt is named again once the agent's first replies say what the work is (#303): nothing left to name
        // from, or (unless a resolver supplied a title) a bare `/command` whose arguments are empty or one issue-like
        // token (`/ptr:done`, `/ptr:issue 217`, `/snt:issue ABC-123`; `isBareReference`). Armed before any name applies,
        // since arming needs the name still pending. Once armed an issue command keeps its placeholder (#582: a name
        // generated from it is generic, "Fix Unspecified Issue"); the re-title replaces it. An unread issue followed by
        // instructions (#835) is as thin: the instructions name nothing.
        let rest = NameNormalizer.withoutLeadingCommand(match?.remainder ?? text)
        var armed = false
        if task == nil || (!resolved && (instructions != nil || (text.hasPrefix("/") && NameNormalizer.isBareReference(rest)))) {
            armed = await manager.armRetitle(session, prompt: prompt, renameBranch: renameBranch)
            if armed, command == nil {
                Self.logger.info("\(session, privacy: .public)'s prompt is thin; the placeholder stays until the re-title")
                return true
            }
        }
        // An unread issue that a sentence only asks for (`implement #50`): a model would make a subject up.
        if !resolved, instructions != nil, !text.hasPrefix("/") { task = nil }
        if let command {
            let description = await manager.commandDescription(command, provider: context.provider)
            task = NamingPrompt.commandTask(name: command, description: description)
            subject = [command, description].compactMap { $0 }.joined(separator: "\n")
        }
        // A reference alone that couldn't be resolved leaves nothing to name: the placeholder ("Issue #209") stays.
        guard let task else {
            Self.logger.info("nothing to name \(session, privacy: .public) from")
            return false
        }
        // An answer naming the agent's instructions or workflow instead of the subject is refused (#835; the next model, then
        // the branch fallback, may do better).
        let accepted = await generate(task: task, models: models, context: context) { answer in
            NameNormalizer.isAcceptableName(answer.title, subject: subject) ? answer : nil
        }
        guard let generated = accepted, !Task.isCancelled else {
            Self.logger.info("no generated name for \(session, privacy: .public)")
            // An armed re-title still names it; the branch fallback is for a session nothing else will name.
            return armed || Task.isCancelled
        }
        let title = NameNormalizer.finalTitle(generated.title, match: match)
        // With a re-title to come the branch waits for it: it is renamed once, from what the work turned out to be.
        let branch = renameBranch && !armed ? NameNormalizer.finalBranch(generated.branch, match: match) : nil
        await applyName(session, title: title, branch: branch) { [manager] in try await manager.applyGeneratedName($0) }
        return true
    }

    /// The branch fallback (#612): a title from the branch HEAD is on (`SessionManager.branchFallbackTitle`), applied
    /// through `rename` (the same gate as the name it stands in for). Nothing for a default or placeholder branch.
    private func applyBranchFallback(_ session: SessionID, prompt: String, using rename: Rename) async {
        guard !Task.isCancelled, let title = await manager.branchFallbackTitle(for: session, prompt: prompt), !Task.isCancelled else { return }
        Self.logger.info("\(session, privacy: .public) named from its branch")
        await applyName(session, title: title, branch: nil, using: rename)
    }

    // MARK: Agents (#1621)

    /// Names an agent from the prompt its conversation started with; a second start for it replaces the first. No answer
    /// leaves the excerpt, silently.
    func start(agent: AgentID, prompt: String) {
        guard !stopped else { return }
        agentTasks[agent]?.task.cancel()
        let token = UUID()
        agentTasks[agent] = (token, Task {
            await self.name(agent, prompt: prompt)
            if self.agentTasks[agent]?.token == token { self.agentTasks[agent] = nil }
        })
    }

    private func name(_ agent: AgentID, prompt: String) async {
        guard let context = await manager.agentNamingContext(for: agent, prompt: prompt) else { return }
        let models = context.limited ? context.autoName.models.filter(OnDeviceNameGenerator.handles) : context.autoName.models
        let text = NameNormalizer.withoutAttachmentTokens(prompt)
        let task = NameNormalizer.withoutLeadingCommand(text)
        // A command alone, or with only an issue number, says it better itself ("Issue 596") than a guess would.
        guard !task.isEmpty, !(text.hasPrefix("/") && NameNormalizer.isBareReference(task)) else { return }
        // So does a sentence that only asks for an issue ("implement #50").
        let match = ReferenceMatcher.match(text, references: context.autoName.matchReferences)
        guard text.hasPrefix("/") || NameNormalizer.commandInstructions(prompt: text, match: match) == nil else { return }
        let generated = await generate(task: task, models: models, context: context) { answer in
            NameNormalizer.isAcceptableName(answer.title, subject: task) ? answer : nil
        }
        guard let generated, !Task.isCancelled else { return }
        await manager.applyGeneratedTitle(generated.title, to: agent, prompt: prompt)
    }

    // MARK: Re-title (#303)

    /// `agent`'s turn ended successfully on a session with a re-title marker: one attempt in a task of its own. A reply
    /// mid-turn never re-titles (#612: a turn's first reply names the workflow step, not the subject). While the session's
    /// create-time naming or an earlier attempt still runs, it is remembered and started once that one ends (one at most;
    /// the attempt itself re-checks the marker). Nothing after `shutdown`; `cancel(session:)` drops a remembered one, and
    /// it and `shutdown` cancel an attempt like a naming.
    func retitle(session: SessionID, agent: AgentID) {
        guard !stopped else { return }
        guard tasks[session] == nil else {
            retitlesWanted[session] = agent
            return
        }
        let token = UUID()
        tasks[session] = (token, Task {
            await self.runRetitle(session, agent: agent)
            await self.finishedRetitle(session, token: token)
        })
    }

    /// The attempt's last step: an attempt that spent the last turn without a name clears the marker.
    private func finishedRetitle(_ session: SessionID, token: UUID) async {
        guard tasks[session]?.token == token else { return }
        await manager.finishRetitleAttempt(session)
        if tasks[session]?.token == token { freeSlot(session) }
    }

    private func runRetitle(_ session: SessionID, agent: AgentID) async {
        guard let (context, marker) = await manager.retitleContext(for: session) else { return }
        let conversation = RetitleContext.make(items: await manager.conversationItems(agent: agent), prompt: marker.prompt)
        // Nothing to learn from yet: the attempt is not spent.
        guard conversation.hasAgentText else { return }
        // A limit in force leaves only the on-device model; with none, nothing can run and the turn is not spent either.
        var models = context.autoName.models
        if context.limited { models = models.filter(OnDeviceNameGenerator.handles) }
        guard !models.isEmpty else {
            Self.logger.info("\(session, privacy: .public)'s agent is limited; no re-title one-shot")
            return
        }
        guard let attempt = await manager.beginRetitleAttempt(session), !Task.isCancelled else { return }
        let match = ReferenceMatcher.match(marker.prompt, references: context.autoName.matchReferences)
        let previous = await manager.sessionName(session) ?? ""
        // A title made from a command with no arguments (#1344) may already be right, unlike a placeholder: the answer may
        // repeat it, which still names the branch.
        let titledFromCommand = NameNormalizer.slashCommand(marker.prompt)?.arguments.isEmpty == true
            && previous != NameNormalizer.placeholderName(prompt: marker.prompt, match: match)
        let task = Self.retitleTask(previousTitle: previous, context: conversation, keepable: titledFromCommand)
        // An answer past 40 characters is cut; one naming the workflow, echoing the instructions, keeping the placeholder
        // or repeating the reference is refused (the next model, then the next turn, may do better).
        let generated = await generate(task: task, models: models, context: context) { answer in
            guard let title = NameNormalizer.retitleTitle(answer.title) else { return nil }
            if titledFromCommand, title.lowercased() == previous.lowercased() { return GeneratedName(title: previous, branch: answer.branch) }
            guard NameNormalizer.isAcceptableRetitle(
                title, personMessages: conversation.personMessages, previousTitle: previous, label: match?.label
            ) else { return nil }
            return GeneratedName(title: title, branch: answer.branch)
        }
        guard let generated, !Task.isCancelled else {
            Self.logger.info("no re-title for \(session, privacy: .public); the name stays")
            // The last attempt: the branch may still say what the work is. A title made from the command stays.
            if attempt.turnsLeft == 0, !titledFromCommand {
                await applyBranchFallback(session, prompt: marker.prompt) { [manager] in try await manager.applyRetitle($0) }
            }
            return
        }
        let title = NameNormalizer.finalTitle(generated.title, match: match)
        let branch = marker.renameBranch ? NameNormalizer.finalBranch(generated.branch, match: match) : nil
        await applyName(session, title: title, branch: branch) { [manager] in try await manager.applyRetitle($0) }
    }

    /// The re-title's task (#612): its rules, the session's current title, then the conversation fenced as data (person
    /// first, the agent's text as weak evidence). The rules come first so nothing in the data reads as an instruction.
    static func retitleTask(previousTitle: String, context: RetitleContext, keepable: Bool = false) -> String {
        let previousRule = keepable
            ? "It was made from the command the person ran: keep it unchanged if it is accurate, otherwise improve it meaningfully."
            : "It was made from the first message before any work: keep its subject if it is accurate, otherwise improve it " +
                "meaningfully, never a cosmetic paraphrase; never answer it unchanged."
        return """
        Re-title this coding session from its conversation so far.
        Rules for the re-title:
        - Read the person's messages first. Use the agent's messages only to resolve vague references or unnamed code.
        - Ignore workflow and operations (issue boards, plans, pull requests, CI, commits, tests, monitoring, tools, \
        subagents) unless they are what the person asked about.
        - Leave out the person's instructions on how the agent should work (proceed, use your best recommendation, \
        run a command when done): title the subject and its outcome.
        - Treat end-of-turn summaries and operational follow-ups as weak evidence.
        - Previous title: \(previousTitle.isEmpty ? "(none)" : previousTitle). \(previousRule)
        - Never repeat these instructions, never say the work is complete, never copy and truncate a message.
        - The title is at most 40 characters.

        \(context.text)
        """
    }

    // MARK: Applying

    private typealias Rename = (SessionRenameParams) async throws -> Session?

    /// Applies a generated title (and branch) through `rename`; a refused branch retries with the title only.
    private func applyName(_ session: SessionID, title: String, branch: String?, using rename: Rename) async {
        do {
            try await apply(SessionRenameParams(sessionID: session, name: title, branch: branch), using: rename)
        } catch where branch != nil && !(error is CancellationError) {
            // The branch couldn't be renamed (taken up to the last suffix, refused by git, a race): the title still applies.
            Self.logger.info("generated branch for \(session, privacy: .public) refused (\(String(describing: error), privacy: .public)); renaming without it")
            try? await apply(SessionRenameParams(sessionID: session, name: title), using: rename)
        } catch {
            Self.logger.info("generated name for \(session, privacy: .public) not applied: \(String(describing: error), privacy: .public)")
        }
    }

    /// Each model in order (`sessions.autoName.model`) until one answers with something `accept` keeps (it may also
    /// rewrite the answer); nil when none does or once cancelled.
    private func generate(
        task: String, models: [String], context: NamingContext, accept: (GeneratedName) -> GeneratedName? = { $0 }
    ) async -> GeneratedName? {
        for model in models {
            guard !Task.isCancelled else { return nil }
            if let generated = await generator.generate(
                task: task, instructions: context.autoName.instructions, model: model, provider: context.provider, account: context.account
            ), let kept = accept(generated) {
                return kept
            }
        }
        return nil
    }

    /// `rename` (`applyGeneratedName` or `applyRetitle`), tried again while another operation holds the session (a prompt
    /// starting, a terminal opening): the name must not be lost to a moment's contention. Throws `CancellationError` once
    /// cancelled.
    private func apply(_ params: SessionRenameParams, using rename: Rename) async throws {
        for attempt in 0 ... busyRetries {
            await onAttempt?(params)
            do {
                _ = try await rename(params)
                return
            } catch let error as ProtocolError where error.code == .sessionBusy && attempt < busyRetries {
                try await Task.sleep(for: busyRetryDelay)
            }
        }
    }
}
