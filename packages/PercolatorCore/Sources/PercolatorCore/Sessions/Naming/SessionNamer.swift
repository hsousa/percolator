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
/// clearing `namePending`. `shutdown` cancels every task (the one-shot's process is killed) and nothing starts after it.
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
        if tasks[session]?.token == token { tasks[session] = nil }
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
        if let match, let resolve = match.reference.resolve, !resolve.isEmpty, !Task.isCancelled,
           let title = await resolver.resolve(resolve, id: match.id, in: context.directory) {
            task = title
        }
        guard !Task.isCancelled else { return }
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
        do {
            try await apply(SessionRenameParams(sessionID: session, name: title, branch: branch))
        } catch where branch != nil && !(error is CancellationError) {
            // The branch couldn't be renamed (taken up to the last suffix, refused by git, a race): the title still applies.
            Self.logger.info("generated branch for \(session, privacy: .public) refused (\(String(describing: error), privacy: .public)); renaming without it")
            try? await apply(SessionRenameParams(sessionID: session, name: title))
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

    /// `applyGeneratedName`, tried again while another operation holds the session (a prompt starting, a terminal
    /// opening): the name must not be lost to a moment's contention. Throws `CancellationError` once cancelled.
    private func apply(_ params: SessionRenameParams) async throws {
        for attempt in 0 ... busyRetries {
            await onAttempt?(params)
            do {
                _ = try await manager.applyGeneratedName(params)
                return
            } catch let error as ProtocolError where error.code == .sessionBusy && attempt < busyRetries {
                try await Task.sleep(for: busyRetryDelay)
            }
        }
    }
}
