import Foundation
import os
import PercolatorProtocol

/// Supplies diff streams and files for `diff.subscribe` and `diff.file`; implemented by `DiffService`.
protocol DiffSubscribing: Sendable {
    func subscribe(_ session: SessionID) async throws -> (summary: DiffSummary, events: AsyncStream<DiffSummary>)
    func file(_ session: SessionID, path: String) async throws -> DiffFile
}

/// Watches the workspaces of the sessions someone is following, recomputes their diff after changes settle, and pushes a
/// new summary only when its content changed. One `SessionWatches` listener per session (the stream is shared with
/// `FileService`), shared by every subscriber and released with the last.
actor DiffService: DiffSubscribing {
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "diff")

    private final class Watch {
        let workspace: URL
        let isWorktree: Bool
        let baseRef: String
        /// Drops batches that only touch ignored paths (build output, #645).
        let filter: IgnoreFilter
        var latest: DiffSummary
        var subscribers: [UUID: AsyncStream<DiffSummary>.Continuation] = [:]
        var token: UUID?
        var debounce: Task<Void, Never>?
        var refreshing = false
        var dirty = false

        init(workspace: URL, isWorktree: Bool, baseRef: String, latest: DiffSummary, filter: IgnoreFilter) {
            self.workspace = workspace
            self.filter = filter
            self.isWorktree = isWorktree
            self.baseRef = baseRef
            self.latest = latest
        }
    }

    private struct Context {
        let session: Session
        let workspace: URL
        let isWorktree: Bool
        let baseRef: String
    }

    private let store: StateStore
    private let configs: ProjectConfigs
    private let computer: DiffComputer
    private let sessionWatches: SessionWatches
    private let debounce: Duration
    /// Each watch's newest summary, shared with `GitStatusService` (#728).
    private let summaries: DiffSummaries?
    private var watches: [SessionID: Watch] = [:]
    private var shuttingDown = false
    /// Sessions `forget` ended (ids are never reused); checked after `subscribe`'s last await.
    private var forgotten: Set<SessionID> = []
    /// Test seam: runs in `subscribe` after its computations, right before it checks for and makes the watch.
    private var beforeWatch: (@Sendable () async -> Void)?
    /// Watcher batches dropped as ignored-only (for tests).
    private var dropped = 0

    init(
        store: StateStore, configs: ProjectConfigs, computer: DiffComputer = DiffComputer(),
        watches: SessionWatches = SessionWatches(), debounce: Duration = .milliseconds(300), summaries: DiffSummaries? = nil
    ) {
        self.store = store
        self.configs = configs
        self.computer = computer
        self.sessionWatches = watches
        self.debounce = debounce
        self.summaries = summaries
    }

    // MARK: Subscribe

    func subscribe(_ sessionID: SessionID) async throws -> (summary: DiffSummary, events: AsyncStream<DiffSummary>) {
        guard !shuttingDown else { throw ProtocolError(code: .internalError, message: "percolatord is shutting down") }
        let context = try await resolve(sessionID)
        if watches[sessionID] == nil {
            let base = await computer.base(workspace: context.workspace, isWorktree: context.isWorktree, baseRef: context.baseRef)
            let (files, truncated) = try await typed { try await computer.summary(workspace: context.workspace, base: base) }
            // Another subscriber may have created the watch while this one computed.
            let (gitDirs, sharedGitDirs) = await computer.externalGitDirs(of: context.workspace)
            if let hook = beforeWatch { await hook() }
            // Forgotten (its project removed) during the awaits above: a watch made now would never be ended.
            guard !forgotten.contains(sessionID) else { throw ProtocolError(code: .notFound, message: "No such session \(sessionID)") }
            if watches[sessionID] == nil, !shuttingDown {
                let summary = DiffSummary(sessionID: sessionID, revision: 1, base: base.label, files: files, truncated: truncated)
                let watch = Watch(
                    workspace: context.workspace, isWorktree: context.isWorktree, baseRef: context.baseRef, latest: summary,
                    filter: IgnoreFilter(root: context.workspace, git: computer.git)
                )
                watches[sessionID] = watch
                summaries?.publish(summary, baseRef: context.baseRef)
                watch.token = sessionWatches.acquire(sessionID, root: context.workspace, gitDirs: gitDirs, sharedGitDirs: sharedGitDirs) { [weak self] events in
                    Task { await self?.changed(sessionID, events) }
                }
            }
        }
        await sessionWatches.ready(sessionID)
        guard let watch = watches[sessionID] else { throw ProtocolError(code: .internalError, message: "percolatord is shutting down") }
        // Nothing suspends from reading `latest` to registering, so the stream continues exactly where the summary ends.
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: DiffSummary.self, bufferingPolicy: .bufferingNewest(1))
        watch.subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.drop(id, from: sessionID) }
        }
        return (watch.latest, stream)
    }

    private func drop(_ id: UUID, from sessionID: SessionID) {
        guard let watch = watches[sessionID] else { return }
        watch.subscribers[id] = nil
        guard watch.subscribers.isEmpty else { return }
        watch.debounce?.cancel()
        if let token = watch.token { sessionWatches.release(sessionID, token: token) }
        watches[sessionID] = nil
        summaries?.remove(sessionID)
    }

    /// Stops the session's watcher and finishes its subscribers' streams.
    private func end(_ sessionID: SessionID) {
        guard let watch = watches.removeValue(forKey: sessionID) else { return }
        summaries?.remove(sessionID)
        watch.debounce?.cancel()
        if let token = watch.token { sessionWatches.release(sessionID, token: token) }
        for continuation in watch.subscribers.values { continuation.finish() }
    }

    /// Ends the watches and streams of sessions that are gone (a removed project's); unknown ids are ignored. Remembers
    /// them, so a subscribe that resolved the session before it went never makes a watch afterwards.
    func forget(_ ids: [SessionID]) {
        forgotten.formUnion(ids)
        for id in ids { end(id) }
    }

    func setBeforeWatchForTesting(_ hook: (@Sendable () async -> Void)?) { beforeWatch = hook }

    /// Number of sessions with a live watcher (for tests).
    func watchCount() -> Int { watches.count }

    /// Watcher batches dropped because they touched only ignored paths (for tests).
    func droppedCount() -> Int { dropped }

    func shutdown() {
        shuttingDown = true
        for sessionID in Array(watches.keys) { end(sessionID) }
    }

    // MARK: Refresh

    /// A watcher batch: dropped when it only touches ignored paths, else marks the diff changed.
    private func changed(_ sessionID: SessionID, _ events: FileEvents) async {
        guard let watch = watches[sessionID] else { return }
        var relevant = watch.filter.cachedVerdict(events)
        if relevant == nil { relevant = await watch.filter.isRelevant(events) }
        guard relevant == true else {
            dropped += 1
            return
        }
        guard watches[sessionID] === watch else { return }
        changed(sessionID)
    }

    private func changed(_ sessionID: SessionID) {
        guard let watch = watches[sessionID] else { return }
        watch.dirty = true
        guard !watch.refreshing, watch.debounce == nil else { return }
        let delay = debounce
        watch.debounce = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.refresh(sessionID)
        }
    }

    private func refresh(_ sessionID: SessionID) async {
        guard let watch = watches[sessionID] else { return }
        watch.debounce = nil
        guard !watch.refreshing else { return }
        watch.refreshing = true
        defer { watch.refreshing = false }
        repeat {
            watch.dirty = false
            // An archived (or deleted) session's workspace may be gone: end the watch and its streams rather than run git
            // there on every change. The client's view of it goes away with the archive.
            let current = await store.session(sessionID)
            guard watches[sessionID] === watch else { return }
            if current == nil || current?.status == .archived {
                end(sessionID)
                return
            }
            do {
                let base = await computer.base(workspace: watch.workspace, isWorktree: watch.isWorktree, baseRef: watch.baseRef)
                let (files, truncated) = try await computer.summary(workspace: watch.workspace, base: base)
                guard watches[sessionID] === watch else { return }
                let next = DiffSummary(
                    sessionID: sessionID, revision: watch.latest.revision + 1, base: base.label, files: files, truncated: truncated
                )
                if !next.sameContent(as: watch.latest) {
                    watch.latest = next
                    summaries?.publish(next, baseRef: watch.baseRef)
                    for continuation in watch.subscribers.values { continuation.yield(next) }
                }
            } catch {
                // A workspace that vanished or a git hiccup: keep the last summary and try again on the next change.
                Self.logger.error("Couldn't refresh the diff of \(sessionID, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        } while watch.dirty && watches[sessionID] === watch
    }

    // MARK: One file

    func file(_ sessionID: SessionID, path: String) async throws -> DiffFile {
        guard Self.isSafe(path) else { throw ProtocolError(code: .invalidRequest, message: "Not a path inside the workspace: \(path)") }
        let context = try await resolve(sessionID)
        let base = await computer.base(workspace: context.workspace, isWorktree: context.isWorktree, baseRef: context.baseRef)
        let files: [DiffFileSummary]
        if let watch = watches[sessionID] {
            files = watch.latest.files
        } else {
            files = try await typed { try await computer.summary(workspace: context.workspace, base: base).files }
        }
        guard let entry = files.first(where: { $0.path == path }) else {
            throw ProtocolError(code: .notFound, message: "No changes in \(path)")
        }
        let result = try await typed { try await computer.file(entry, workspace: context.workspace, base: base) }
        return DiffFile(
            sessionID: sessionID, path: path, hash: entry.hash, isBinary: result.isBinary, tooLarge: result.tooLarge, hunks: result.hunks
        )
    }

    /// A relative path with no `..` component and no NUL: the only kind that may reach git's pathspec.
    static func isSafe(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\0") else { return false }
        return !path.split(separator: "/", omittingEmptySubsequences: false).contains("..")
    }

    // MARK: Lookup

    private func resolve(_ id: SessionID) async throws -> Context {
        guard let session = await store.session(id), let project = await store.project(session.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such session \(id)")
        }
        guard project.isGitRepository else {
            throw ProtocolError(code: .notAGitRepo, message: "\(project.name) is not a git repository")
        }
        guard session.status != .archived else {
            throw ProtocolError(code: .invalidRequest, message: "\(session.name) is archived")
        }
        let workspace = session.workspace(in: project)
        switch session.workspace {
        case .root:
            return Context(session: session, workspace: workspace, isWorktree: false, baseRef: "HEAD")
        case let .worktree(_, _, baseRef, _):
            let configured = await configs.config(for: project).baseRef
            return Context(session: session, workspace: workspace, isWorktree: true, baseRef: baseRef ?? configured)
        }
    }

    /// Git failures surface as the protocol's `gitFailed`.
    private func typed<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let error as GitError {
            throw ProtocolError(code: .gitFailed, message: error.description)
        } catch let error as CocoaError {
            throw ProtocolError(code: .gitFailed, message: error.localizedDescription)
        }
    }
}
