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
/// reference's title (when its config has a resolver), asks the generator for a title and branch, and applies them
/// through `SessionManager.applyGeneratedName` (only while the session still waits for its name, so the person's own
/// rename or an archive always wins). Every failure keeps the placeholder, silently; whatever happens, the task ends by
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
    /// A reply or turn end that found the session's slot taken (#582): its re-title runs once the slot frees. A final one
    /// (turn end) is never replaced by a provisional one (reply).
    private var retitlesWanted: [SessionID: (agent: AgentID, final: Bool)] = [:]
    /// Sessions whose provisional title (a reply's, #582) was tried: one per session, later replies wait for the turn end.
    private var provisioned: Set<SessionID> = []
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
            await self.name(session, prompt: prompt, match: match, renameBranch: renameBranch)
            await self.finished(session, token: token)
        })
    }

    /// Cancels the session's naming (the person renamed or archived it; a one-shot in flight is killed); its task still
    /// clears `namePending` on the way out.
    func cancel(session: SessionID) {
        retitlesWanted[session] = nil
        provisioned.remove(session)
        tasks[session]?.task.cancel()
    }

    /// Cancels every naming (killing a one-shot in flight) and waits for them; nothing starts afterwards. Each cancelled
    /// task still clears its session's `namePending` on the way out; a daemon that dies instead leaves it for the next
    /// start's `reconcile`.
    func shutdown() async {
        stopped = true
        let running = tasks.values.map(\.task)
        for task in running { task.cancel() }
        for task in running { await task.value }
    }

    /// Waits for every naming started so far (tests).
    func waitForIdle() async {
        while let task = tasks.values.first?.task { await task.value }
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
        if let wanted = retitlesWanted.removeValue(forKey: session) { retitle(session: session, agent: wanted.agent, final: wanted.final) }
    }

    private func name(_ session: SessionID, prompt: String, match: ReferenceMatch?, renameBranch: Bool) async {
        guard let context = await manager.namingContext(for: session) else { return }
        // A limit in force would only fail the one-shot (and spend nothing useful): only the on-device model (no account)
        // is still tried; without it the placeholder stays.
        var models = context.autoName.models
        if context.limited {
            models = models.filter(OnDeviceNameGenerator.handles)
            guard !models.isEmpty else {
                Self.logger.info("\(session, privacy: .public)'s agent is limited; no naming one-shot")
                return
            }
        }
        // With a reference, what is named is the prompt with the reference and a leading command removed.
        var task: String? = match.map { NameNormalizer.withoutLeadingCommand($0.remainder) } ?? prompt
        if task?.isEmpty == true { task = nil }
        var resolved = false
        if let match, let resolve = match.reference.resolve, !resolve.isEmpty, !Task.isCancelled,
           let title = await resolver.resolve(resolve, id: match.id, in: context.directory) {
            task = title
            resolved = true
        }
        guard !Task.isCancelled else { return }
        // A thin prompt is named again once the agent's first replies say what the work is (#303): nothing left to name
        // from, or (unless a resolver supplied a title) a bare `/command` whose arguments are empty or one issue-like
        // token (`/ptr:done`, `/ptr:issue 217`, `/snt:issue ABC-123`; `isBareReference`). Armed before any name applies,
        // since arming needs the name still pending. Once armed the placeholder stays (#582): a name generated from the
        // command alone is generic ("Fix Unspecified Issue") and worse than the excerpt; the re-title replaces it.
        let rest = NameNormalizer.withoutLeadingCommand(match?.remainder ?? prompt)
        if task == nil || (!resolved && prompt.hasPrefix("/") && NameNormalizer.isBareReference(rest)) {
            guard !(await manager.armRetitle(session, prompt: prompt, renameBranch: renameBranch)) else {
                Self.logger.info("\(session, privacy: .public)'s prompt is thin; the placeholder stays until the re-title")
                return
            }
        }
        // A reference alone that couldn't be resolved leaves nothing to name: the placeholder ("Issue #209") stays.
        guard let task else {
            Self.logger.info("nothing to name \(session, privacy: .public) from; the placeholder stays")
            return
        }
        guard let generated = await generate(task: task, models: models, context: context), !Task.isCancelled else {
            Self.logger.info("no generated name for \(session, privacy: .public); the placeholder stays")
            return
        }
        let title = NameNormalizer.finalTitle(generated.title, match: match)
        let branch = renameBranch ? NameNormalizer.finalBranch(generated.branch, match: match) : nil
        await applyName(session, title: title, branch: branch) { [manager] in try await manager.applyGeneratedName($0) }
    }

    // MARK: Re-title (#303)

    /// `agent`'s turn ended successfully (`final`) or it replied mid-turn (`SessionManager.agentReplied`, #582) on a
    /// session with a re-title marker: one attempt in a task of its own. A reply's is provisional: the title only, no turn
    /// spent, the marker kept, once per session (a branch renamed under the working agent could break its git work, and
    /// the turn's result names the work better than its opening line). While the session's create-time naming or an
    /// earlier attempt still runs, it is remembered and started once that one ends (one at most, a final one kept over a
    /// provisional one; the attempt itself re-checks the marker). Nothing after `shutdown`; `cancel(session:)` drops a
    /// remembered one, and it and `shutdown` cancel an attempt like a naming.
    func retitle(session: SessionID, agent: AgentID, final: Bool) {
        guard !stopped, final || !provisioned.contains(session) else { return }
        guard tasks[session] == nil else {
            if final || retitlesWanted[session]?.final != true { retitlesWanted[session] = (agent, final) }
            return
        }
        let token = UUID()
        tasks[session] = (token, Task {
            await self.runRetitle(session, agent: agent, final: final)
            await self.finishedRetitle(session, token: token)
        })
    }

    /// The attempt's last step: an attempt that spent the last turn without a name clears the marker.
    private func finishedRetitle(_ session: SessionID, token: UUID) async {
        guard tasks[session]?.token == token else { return }
        await manager.finishRetitleAttempt(session)
        if tasks[session]?.token == token { freeSlot(session) }
    }

    private func runRetitle(_ session: SessionID, agent: AgentID, final: Bool) async {
        guard let (context, marker) = await manager.retitleContext(for: session) else { return }
        let reply = await manager.latestReplyText(agent: agent)
        // Nothing to learn from yet: the attempt is not spent.
        guard !reply.isEmpty else { return }
        // A limit in force leaves only the on-device model; with none, nothing can run and the turn is not spent either.
        var models = context.autoName.models
        if context.limited { models = models.filter(OnDeviceNameGenerator.handles) }
        guard !models.isEmpty else {
            Self.logger.info("\(session, privacy: .public)'s agent is limited; no re-title one-shot")
            return
        }
        if final {
            guard await manager.beginRetitleAttempt(session) != nil, !Task.isCancelled else { return }
        } else {
            guard !provisioned.contains(session) else { return }
            provisioned.insert(session)
        }
        let match = ReferenceMatcher.match(marker.prompt, references: context.autoName.matchReferences)
        let asked = NameNormalizer.withoutLeadingCommand(match?.remainder ?? marker.prompt)
        // A bare reference leaves nothing asked: the one-shot is told the reference itself (`#217`).
        let task = Self.retitleTask(request: asked.isEmpty ? match?.label ?? "" : asked, reply: reply)
        guard let generated = await generate(task: task, models: models, context: context), !Task.isCancelled else {
            Self.logger.info("no re-title for \(session, privacy: .public); the name stays")
            return
        }
        let title = NameNormalizer.finalTitle(generated.title, match: match)
        guard final else {
            await applyName(session, title: title, branch: nil) { [manager] in try await manager.applyProvisionalRetitle($0) }
            return
        }
        let branch = marker.renameBranch ? NameNormalizer.finalBranch(generated.branch, match: match) : nil
        await applyName(session, title: title, branch: branch) { [manager] in try await manager.applyRetitle($0) }
    }

    /// The re-title's task: what the person asked (the prompt without its reference and leading command) and how the
    /// agent's reply began.
    static func retitleTask(request: String, reply: String) -> String {
        let asked = request.trimmingCharacters(in: .whitespacesAndNewlines)
        return """
        The person's first message: \(asked.isEmpty ? "(only a command or reference)" : asked)
        The agent's latest reply began: \(reply)
        Name the session after what the work is about.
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

    /// Each model in order (`sessions.autoName.model`) until one answers; nil when none does or once cancelled.
    private func generate(task: String, models: [String], context: NamingContext) async -> GeneratedName? {
        for model in models {
            guard !Task.isCancelled else { return nil }
            if let generated = await generator.generate(
                task: task, instructions: context.autoName.instructions, model: model, provider: context.provider, account: context.account
            ) {
                return generated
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
