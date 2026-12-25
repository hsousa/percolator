import Foundation
import os
import PercolatorProtocol

/// Supplies diff streams and files for `diff.subscribe`, `diff.file`, `diff.blob` and `diff.commit`; implemented by
/// `DiffService`.
protocol DiffSubscribing: Sendable {
    func subscribe(_ session: SessionID, scope: DiffScope) async throws -> (summary: DiffSummary, events: AsyncStream<DiffSummary>)
    func file(_ session: SessionID, path: String, target: DiffTarget) async throws -> DiffFile
    func blob(_ session: SessionID, path: String, side: DiffBlobSide, sizeOnly: Bool, target: DiffTarget) async throws -> DiffBlob
    func commit(_ session: SessionID, sha: String) async throws -> DiffSummary
}

extension DiffSubscribing {
    func subscribe(_ session: SessionID) async throws -> (summary: DiffSummary, events: AsyncStream<DiffSummary>) {
        try await subscribe(session, scope: .session)
    }

    func file(_ session: SessionID, path: String) async throws -> DiffFile {
        try await file(session, path: path, target: .live(.session))
    }
}

/// Watches the workspaces of the sessions someone is following, recomputes their diff after changes settle, and pushes a
/// new summary only when its content changed. One watch per session and scope (#1154), each with its own `SessionWatches`
/// listener (the stream is shared with `FileService` and the other scope), shared by every subscriber of that scope and
/// released with the last. Every summary carries the session's commits since its base.
actor DiffService: DiffSubscribing {
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "diff")

    private struct WatchKey: Hashable {
        let session: SessionID
        let scope: DiffScope
    }

    private final class Watch {
        let scope: DiffScope
        let workspace: URL
        let isWorktree: Bool
        let baseRef: String
        /// Follows the session's: the merge queue moves it with the project folder (#1605).
        var startHead: String?
        /// Drops batches that only touch ignored paths (build output, #645).
        let filter: IgnoreFilter
        var latest: DiffSummary
        /// What `latest` was computed against: hunks and blobs read there, so they always match the summary shown.
        var base: DiffBase
        var subscribers: [UUID: AsyncStream<DiffSummary>.Continuation] = [:]
        var token: UUID?
        var debounce: Task<Void, Never>?
        var refreshing = false
        var dirty = false

        init(scope: DiffScope, context: Context, latest: DiffSummary, base: DiffBase, filter: IgnoreFilter) {
            self.scope = scope
            self.base = base
            workspace = context.workspace
            self.filter = filter
            isWorktree = context.isWorktree
            baseRef = context.baseRef
            startHead = context.startHead
            self.latest = latest
        }

        var context: Context { Context(workspace: workspace, isWorktree: isWorktree, baseRef: baseRef, startHead: startHead) }

        /// The ref this watch's summary is shared under (#728, `DiffSummaries`): what `GitStatusService` measures from
        /// (a worktree's base ref, `HEAD`) only for the watch measured the same way; a root session's Session scope gets
        /// its own key, so it marks the session watched without feeding the sidebar's +/− (#1154).
        var sharedRef: String {
            switch scope {
            case .session: isWorktree ? baseRef : "@start"
            case .uncommitted: isWorktree ? "@uncommitted" : baseRef
            }
        }
    }

    private struct Context {
        let workspace: URL
        let isWorktree: Bool
        let baseRef: String
        let startHead: String?
    }

    private let store: StateStore
    private let configs: ProjectConfigs
    private let computer: DiffComputer
    private let sessionWatches: SessionWatches
    private let debounce: Duration
    /// Each watch's newest summary, shared with `GitStatusService` (#728).
    private let summaries: DiffSummaries?
    /// Largest side `blob` sends bytes for (`DiffBlob.maxBytes`; tests pass less).
    private let maxBlobBytes: Int64
    private var watches: [WatchKey: Watch] = [:]
    /// Commit diffs a client asked for (#1154), newest last: a commit never changes, so its cards' reads reuse them.
    private var commitDiffs: [(session: SessionID, sha: String, base: DiffBase, files: [DiffFileSummary], truncated: Bool)] = []
    private static let maxCommitDiffs = 8
    private var shuttingDown = false
    /// Sessions `forget` ended (ids are never reused); checked after `subscribe`'s last await.
    private var forgotten: Set<SessionID> = []
    /// Test seam: runs in `subscribe` after its computations, right before it checks for and makes the watch.
    private var beforeWatch: (@Sendable () async -> Void)?
    /// Watcher batches dropped as ignored-only (for tests).
    private var dropped = 0

    init(
        store: StateStore, configs: ProjectConfigs, computer: DiffComputer = DiffComputer(),
        watches: SessionWatches = SessionWatches(), debounce: Duration = .milliseconds(300), summaries: DiffSummaries? = nil,
        maxBlobBytes: Int64 = DiffBlob.maxBytes
    ) {
        self.maxBlobBytes = maxBlobBytes
        self.store = store
        self.configs = configs
        self.computer = computer
        self.sessionWatches = watches
        self.debounce = debounce
        self.summaries = summaries
    }

    // MARK: Subscribe

    func subscribe(_ sessionID: SessionID, scope: DiffScope) async throws -> (summary: DiffSummary, events: AsyncStream<DiffSummary>) {
        guard !shuttingDown else { throw ProtocolError(code: .internalError, message: "percolatord is shutting down") }
        let context = try await resolve(sessionID)
        let key = WatchKey(session: sessionID, scope: scope)
        if watches[key] == nil {
            let computed = try await typed { try await compute(context, scope: scope) }
            let (base, files, truncated, commits) = (computed.base, computed.files, computed.truncated, computed.commits)
            // Another subscriber may have created the watch while this one computed.
            let (gitDirs, sharedGitDirs) = await computer.externalGitDirs(of: context.workspace)
            if let hook = beforeWatch { await hook() }
            // Forgotten (its project removed) during the awaits above: a watch made now would never be ended.
            guard !forgotten.contains(sessionID) else { throw ProtocolError(code: .notFound, message: "No such session \(sessionID)") }
            if watches[key] == nil, !shuttingDown {
                let summary = Self.summary(sessionID, revision: 1, scope: scope, base: base, files: files, truncated: truncated, commits: commits)
                let watch = Watch(
                    scope: scope, context: context, latest: summary, base: base, filter: IgnoreFilter(root: context.workspace, git: computer.git)
                )
                watches[key] = watch
                summaries?.publish(summary, baseRef: watch.sharedRef)
                watch.token = sessionWatches.acquire(sessionID, root: context.workspace, gitDirs: gitDirs, sharedGitDirs: sharedGitDirs) { [weak self] events in
                    Task { await self?.changed(key, events) }
                }
            }
        }
        await sessionWatches.ready(sessionID)
        guard let watch = watches[key] else { throw ProtocolError(code: .internalError, message: "percolatord is shutting down") }
        // Nothing suspends from reading `latest` to registering, so the stream continues exactly where the summary ends.
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: DiffSummary.self, bufferingPolicy: .bufferingNewest(1))
        watch.subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.drop(id, from: key) }
        }
        return (watch.latest, stream)
    }

    /// `scope`'s base and files, with the session's commits since its own base (the session scope's).
    private func compute(
        _ context: Context, scope: DiffScope
    ) async throws -> (base: DiffBase, files: [DiffFileSummary], truncated: Bool, commits: (commits: [DiffCommit], truncated: Bool)) {
        let sessionBase = await base(context, scope: .session)
        let base = scope == .session ? sessionBase : await self.base(context, scope: scope)
        let (files, truncated) = try await computer.summary(workspace: context.workspace, base: base)
        return (base, files, truncated, await computer.commits(since: sessionBase, workspace: context.workspace))
    }

    /// Session: a worktree's merge-base, a root session's start; uncommitted: `HEAD`.
    private func base(_ context: Context, scope: DiffScope) async -> DiffBase {
        switch scope {
        case .session:
            await computer.base(workspace: context.workspace, isWorktree: context.isWorktree, baseRef: context.baseRef, startHead: context.startHead)
        case .uncommitted:
            await computer.base(workspace: context.workspace, isWorktree: false, baseRef: "HEAD")
        }
    }

    private static func summary(
        _ sessionID: SessionID, revision: UInt64, scope: DiffScope, base: DiffBase, files: [DiffFileSummary], truncated: Bool,
        commits: (commits: [DiffCommit], truncated: Bool)
    ) -> DiffSummary {
        DiffSummary(
            sessionID: sessionID, revision: revision, base: base.label, files: files, truncated: truncated,
            scope: scope == .session ? nil : scope, commits: commits.commits, commitsTruncated: commits.truncated
        )
    }

    private func drop(_ id: UUID, from key: WatchKey) {
        guard let watch = watches[key] else { return }
        watch.subscribers[id] = nil
        guard watch.subscribers.isEmpty else { return }
        watch.debounce?.cancel()
        if let token = watch.token { sessionWatches.release(key.session, token: token) }
        watches[key] = nil
        summaries?.remove(key.session, baseRef: watch.sharedRef)
    }

    /// Stops the session's watchers (every scope) and finishes their subscribers' streams.
    private func end(_ sessionID: SessionID) {
        for scope in [DiffScope.session, .uncommitted] {
            let key = WatchKey(session: sessionID, scope: scope)
            guard let watch = watches.removeValue(forKey: key) else { continue }
            summaries?.remove(sessionID, baseRef: watch.sharedRef)
            watch.debounce?.cancel()
            if let token = watch.token { sessionWatches.release(sessionID, token: token) }
            for continuation in watch.subscribers.values { continuation.finish() }
        }
    }

    /// Ends the watches and streams of sessions that are gone (a removed project's); unknown ids are ignored. Remembers
    /// them, so a subscribe that resolved the session before it went never makes a watch afterwards.
    func forget(_ ids: [SessionID]) {
        forgotten.formUnion(ids)
        commitDiffs.removeAll { ids.contains($0.session) }
        for id in ids { end(id) }
    }

    func setBeforeWatchForTesting(_ hook: (@Sendable () async -> Void)?) { beforeWatch = hook }

    /// Number of live watches, one per session and scope (for tests).
    func watchCount() -> Int { watches.count }

    /// Watcher batches dropped because they touched only ignored paths (for tests).
    func droppedCount() -> Int { dropped }

    func shutdown() {
        shuttingDown = true
        for sessionID in Set(watches.keys.map(\.session)) { end(sessionID) }
    }

    // MARK: Refresh

    /// A watcher batch: dropped when it only touches ignored paths, else marks the diff changed.
    private func changed(_ key: WatchKey, _ events: FileEvents) async {
        guard let watch = watches[key] else { return }
        var relevant = watch.filter.cachedVerdict(events)
        if relevant == nil { relevant = await watch.filter.isRelevant(events) }
        guard relevant == true else {
            dropped += 1
            return
        }
        guard watches[key] === watch else { return }
        changed(key)
    }

    private func changed(_ key: WatchKey) {
        guard let watch = watches[key] else { return }
        watch.dirty = true
        guard !watch.refreshing, watch.debounce == nil else { return }
        let delay = debounce
        watch.debounce = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.refresh(key)
        }
    }

    private func refresh(_ key: WatchKey) async {
        guard let watch = watches[key] else { return }
        watch.debounce = nil
        guard !watch.refreshing else { return }
        watch.refreshing = true
        defer { watch.refreshing = false }
        repeat {
            watch.dirty = false
            // An archived (or deleted) session's workspace may be gone: end the watch and its streams rather than run git
            // there on every change. The client's view of it goes away with the archive.
            let current = await store.session(key.session)
            guard watches[key] === watch else { return }
            if current == nil || current?.status == .archived {
                end(key.session)
                return
            }
            if !watch.isWorktree { watch.startHead = current?.startHead }
            do {
                let (base, files, truncated, commits) = try await compute(watch.context, scope: key.scope)
                guard watches[key] === watch else { return }
                let next = Self.summary(
                    key.session, revision: watch.latest.revision + 1, scope: key.scope, base: base, files: files, truncated: truncated,
                    commits: commits
                )
                if !next.sameContent(as: watch.latest) {
                    watch.latest = next
                    watch.base = base
                    summaries?.publish(next, baseRef: watch.sharedRef)
                    for continuation in watch.subscribers.values { continuation.yield(next) }
                }
            } catch {
                // A workspace that vanished or a git hiccup: keep the last summary and try again on the next change.
                Self.logger.error("Couldn't refresh the diff of \(key.session, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        } while watch.dirty && watches[key] === watch
    }

    // MARK: One file

    func file(_ sessionID: SessionID, path: String, target: DiffTarget) async throws -> DiffFile {
        let (context, base, entry) = try await changed(sessionID, path: path, target: target)
        let result = try await typed { try await computer.file(entry, workspace: context.workspace, base: base) }
        return DiffFile(
            sessionID: sessionID, path: path, hash: entry.hash, isBinary: result.isBinary, tooLarge: result.tooLarge, hunks: result.hunks
        )
    }

    /// `path`'s entry in the target's diff (a live scope's newest summary, else a fresh one; a listed commit's own) with
    /// what it was computed against. A path that isn't safe is `invalidRequest`; one without changes, or a commit not in
    /// the session's list, `notFound`.
    private func changed(_ sessionID: SessionID, path: String, target: DiffTarget) async throws -> (Context, DiffBase, DiffFileSummary) {
        guard Self.isSafe(path) else { throw ProtocolError(code: .invalidRequest, message: "Not a path inside the workspace: \(path)") }
        let context = try await resolve(sessionID)
        let base: DiffBase
        let files: [DiffFileSummary]
        switch target {
        case .live(let scope):
            if let watch = watches[WatchKey(session: sessionID, scope: scope)] {
                (base, files) = (watch.base, watch.latest.files)
            } else {
                base = await self.base(context, scope: scope)
                files = try await typed { try await computer.summary(workspace: context.workspace, base: base).files }
            }
        case .commit(let sha):
            let diff = try await commitDiff(sha, of: sessionID, context: context, listing: false)
            (base, files) = (diff.base, diff.files)
        }
        guard let entry = files.first(where: { $0.path == path }) else {
            throw ProtocolError(code: .notFound, message: "No changes in \(path)")
        }
        return (context, base, entry)
    }

    // MARK: One commit

    /// A commit from the session's list (#1154) as a summary of its own changes: `notFound` for any other commit, so a
    /// client reads only commits made since the session's base.
    func commit(_ sessionID: SessionID, sha: String) async throws -> DiffSummary {
        let context = try await resolve(sessionID)
        let diff = try await commitDiff(sha, of: sessionID, context: context, listing: true)
        return DiffSummary(sessionID: sessionID, revision: 1, base: diff.base.label, files: diff.files, truncated: diff.truncated, commit: sha)
    }

    /// `sha`'s diff: the cached one (it was listed when computed), else checked against the session's list (`listing`, or
    /// whenever not cached) and computed.
    private func commitDiff(
        _ sha: String, of sessionID: SessionID, context: Context, listing: Bool
    ) async throws -> (base: DiffBase, files: [DiffFileSummary], truncated: Bool) {
        if !listing, let cached = commitDiffs.last(where: { $0.session == sessionID && $0.sha == sha }) {
            return (cached.base, cached.files, cached.truncated)
        }
        let base: DiffBase
        do {
            base = try await listedCommit(sha, of: sessionID, context: context)
        } catch {
            // No longer the session's (a reset): its cached diff goes too.
            commitDiffs.removeAll { $0.session == sessionID && $0.sha == sha }
            throw error
        }
        let (files, truncated) = try await typed { try await computer.summary(workspace: context.workspace, base: base) }
        commitDiffs.removeAll { $0.session == sessionID && $0.sha == sha }
        commitDiffs.append((sessionID, sha, base, files, truncated))
        if commitDiffs.count > Self.maxCommitDiffs { commitDiffs.removeFirst(commitDiffs.count - Self.maxCommitDiffs) }
        return (base, files, truncated)
    }

    /// `sha`'s diff once it is in the session's commit list (the watch's newest, else a fresh one).
    private func listedCommit(_ sha: String, of sessionID: SessionID, context: Context) async throws -> DiffBase {
        let listed: [DiffCommit]
        if let watch = watches[WatchKey(session: sessionID, scope: .session)] ?? watches[WatchKey(session: sessionID, scope: .uncommitted)],
           watch.latest.commits?.contains(where: { $0.sha == sha }) == true {
            listed = watch.latest.commits ?? []
        } else {
            listed = await computer.commits(since: await base(context, scope: .session), workspace: context.workspace).commits
        }
        guard listed.contains(where: { $0.sha == sha }) else {
            throw ProtocolError(code: .notFound, message: "\(sha.prefix(7)) isn't one of this session's commits")
        }
        return try await typed { try await computer.commitBase(sha, workspace: context.workspace) }
    }

    // MARK: One side's bytes

    /// One side of a changed file (#1153): its size, and its bytes unless `sizeOnly` or over `maxBlobBytes`. The base is
    /// git's object at the diff's base (`oldPath` for a rename); the current side the workspace file, confined and never
    /// through a symlink, or (a commit's diff) git's object in that commit. A side the file has none of (an added file's
    /// base, a deleted file's current) is `notFound`.
    func blob(_ sessionID: SessionID, path: String, side: DiffBlobSide, sizeOnly: Bool, target: DiffTarget) async throws -> DiffBlob {
        let (context, base, entry) = try await changed(sessionID, path: path, target: target)
        let limit = sizeOnly ? nil : maxBlobBytes
        let read: (size: Int64, data: Data?)
        switch side {
        case .base:
            guard entry.status != .added, entry.status != .untracked else {
                throw ProtocolError(code: .notFound, message: "\(path) is new: it has no earlier version")
            }
            read = try await typed { try await computer.baseBlob(entry.oldPath ?? path, at: base, workspace: context.workspace, limit: limit) }
        case .current:
            guard entry.status != .deleted else { throw ProtocolError(code: .notFound, message: "\(path) was deleted") }
            if let commit = base.to {
                read = try await typed {
                    try await computer.baseBlob(path, at: DiffBase(revision: commit, label: ""), workspace: context.workspace, limit: limit)
                }
            } else {
                // The canonical root and the path as written (`isSafe`: relative, no `..`), never resolved: a symlink anywhere
                // below the root hits `O_NOFOLLOW_ANY` and reads as missing, inside the workspace or not.
                let workspace = context.workspace
                read = try await BlockingIO.run {
                    try DiffComputer.currentBlob(at: workspace.canonicalized.appending(path: path), path: path, limit: limit)
                }
            }
        }
        return DiffBlob(sessionID: sessionID, path: path, side: side, size: read.size, data: read.data)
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
            return Context(workspace: workspace, isWorktree: false, baseRef: "HEAD", startHead: session.startHead)
        case let .worktree(_, _, baseRef, _):
            let configured = await configs.config(for: project).baseRef
            return Context(workspace: workspace, isWorktree: true, baseRef: baseRef ?? configured, startHead: nil)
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
