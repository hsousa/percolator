import Foundation
import os
import PercolatorProtocol

/// Supplies diff streams and files for `diff.subscribe` and `diff.file`; implemented by `DiffService`.
protocol DiffSubscribing: Sendable {
    func subscribe(_ session: SessionID) async throws -> (summary: DiffSummary, events: AsyncStream<DiffSummary>)
    func file(_ session: SessionID, path: String) async throws -> DiffFile
}

/// Watches the workspaces of the sessions someone is following, recomputes their diff after changes settle, and pushes a
/// new summary only when its content changed. One watcher per session, shared by every subscriber and stopped with the last.
actor DiffService: DiffSubscribing {
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "diff")

    private final class Watch {
        let workspace: URL
        let isWorktree: Bool
        let baseRef: String
        var latest: DiffSummary
        var subscribers: [UUID: AsyncStream<DiffSummary>.Continuation] = [:]
        var handle: (any FileWatchHandle)?
        var debounce: Task<Void, Never>?
        var refreshing = false
        var dirty = false

        init(workspace: URL, isWorktree: Bool, baseRef: String, latest: DiffSummary) {
            self.workspace = workspace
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
    private let watching: any FileWatching
    private let debounce: Duration
    private var watches: [SessionID: Watch] = [:]
    private var shuttingDown = false

    init(
        store: StateStore, configs: ProjectConfigs, computer: DiffComputer = DiffComputer(),
        watching: any FileWatching = FSEventsWatching(), debounce: Duration = .milliseconds(300)
    ) {
        self.store = store
        self.configs = configs
        self.computer = computer
        self.watching = watching
        self.debounce = debounce
    }

    // MARK: Subscribe

    func subscribe(_ sessionID: SessionID) async throws -> (summary: DiffSummary, events: AsyncStream<DiffSummary>) {
        guard !shuttingDown else { throw ProtocolError(code: .internalError, message: "percolatord is shutting down") }
        let context = try await resolve(sessionID)
        if watches[sessionID] == nil {
            let base = await computer.base(workspace: context.workspace, isWorktree: context.isWorktree, baseRef: context.baseRef)
            let (files, truncated) = try await typed { try await computer.summary(workspace: context.workspace, base: base) }
            // Another subscriber may have created the watch while this one computed.
            let (gitDirs, sharedGitDirs) = await externalGitDirs(of: context.workspace)
            if watches[sessionID] == nil, !shuttingDown {
                let summary = DiffSummary(sessionID: sessionID, revision: 1, base: base.label, files: files, truncated: truncated)
                let watch = Watch(workspace: context.workspace, isWorktree: context.isWorktree, baseRef: context.baseRef, latest: summary)
                watches[sessionID] = watch
                watch.handle = watching.watch(context.workspace, gitDirs: gitDirs, sharedGitDirs: sharedGitDirs) { [weak self] in
                    Task { await self?.changed(sessionID) }
                }
            }
        }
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

    /// The git directory and common directory when they live outside the workspace (a linked worktree): its HEAD, index
    /// and the shared refs are there, not under the workspace's `.git` file. The worktree's own directory keeps HEAD, index
    /// and refs; the common directory (when it is another one) is `shared`: the main checkout and every other worktree
    /// write its HEAD and index, so only its refs count.
    private func externalGitDirs(of workspace: URL) async -> (own: [URL], shared: [URL]) {
        let root = workspace.canonicalized.path
        func resolve(_ flag: String) async -> URL? {
            guard let output = try? await computer.read(["rev-parse", flag], in: workspace) else { return nil }
            let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let url = (text.hasPrefix("/") ? URL(fileURLWithPath: text) : workspace.appending(path: text)).canonicalized
            return url.path.hasPrefix(root + "/") ? nil : url
        }
        let own = await resolve("--absolute-git-dir")
        let common = await resolve("--git-common-dir")
        return (own.map { [$0] } ?? [], common.flatMap { $0 == own ? nil : [$0] } ?? [])
    }

    private func drop(_ id: UUID, from sessionID: SessionID) {
        guard let watch = watches[sessionID] else { return }
        watch.subscribers[id] = nil
        guard watch.subscribers.isEmpty else { return }
        watch.debounce?.cancel()
        watch.handle?.stop()
        watches[sessionID] = nil
    }

    /// Stops the session's watcher and finishes its subscribers' streams.
    private func end(_ sessionID: SessionID) {
        guard let watch = watches.removeValue(forKey: sessionID) else { return }
        watch.debounce?.cancel()
        watch.handle?.stop()
        for continuation in watch.subscribers.values { continuation.finish() }
    }

    /// Number of sessions with a live watcher (for tests).
    func watchCount() -> Int { watches.count }

    func shutdown() {
        shuttingDown = true
        for sessionID in Array(watches.keys) { end(sessionID) }
    }

    // MARK: Refresh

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
        let workspace = AgentSupervisor.workspace(of: session, in: project)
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
