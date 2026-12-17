import Foundation
import os
import PercolatorProtocol
import Synchronization

/// What `files.*` needs from the daemon; implemented by `FileService`. Tests script their own.
protocol FilesServing: Sendable {
    func list(_ session: SessionID, path: String) async throws -> FileListing
    func read(_ session: SessionID, path: String) async throws -> FileContent
    func search(_ session: SessionID, query: String) async throws -> FileSearchResult
    /// Batches of folders whose listing may have changed; ends when the session is archived or deleted, or the service
    /// shuts down.
    func subscribe(_ session: SessionID) async throws -> AsyncStream<FilesChanged>
    /// `files.readRange` (#474): one chunk of a file `read` may read.
    func readRange(_ session: SessionID, path: String, offset: Int, length: Int) async throws -> FileChunk
    /// `files.watch` (#474): changes to one file `read` may read; ends when the session is archived or deleted, or the
    /// service shuts down.
    func watch(_ session: SessionID, path: String) async throws -> AsyncStream<FileChange>
    /// `preview.open` (#475): `path` if `read` may read it, in the form a preview tab stores (its dedup key).
    /// `touchedByCaller`: an agent's own tool call (#478), which touches `path` itself (ADR 0004).
    func previewPath(_ session: SessionID, path: String, touchedByCaller: Bool) async throws -> String
    /// `browser.open` `path` (ADR 0022): the `file://` URL of an existing regular file, no read scope.
    func browserFileURL(_ session: SessionID, path: String) async throws -> String
    /// A panel's `composer.insert` of a path (#1425): the canonical URL of `path` if `read` may read it; the caller opens
    /// it `O_NOFOLLOW_ANY`.
    func readableURL(_ session: SessionID, path: String) async throws -> URL
    /// `editor.open` (#1168, ADR 0038): the file's buffer, held for the caller until `editorClose` or its pushes end.
    func editorOpen(_ params: EditorOpenParams) async throws -> EditorHold
    /// `editor.edit`: the revision the edit became.
    func editorEdit(_ params: EditorEditParams, holder: UInt64) async throws -> Int
    /// `editor.close` (or the connection gone): returns once the last holder's flush landed.
    func editorClose(_ target: EditorBufferTarget, holder: UInt64) async
    /// `editor.saveCopy` (#1175): the held buffer's text as a new workspace file.
    func editorSaveCopy(_ params: EditorSaveCopyParams, holder: UInt64) async throws
    /// `editor.select` (#1174) for `holder`.
    func editorSelect(_ params: EditorSelectParams, holder: UInt64) async throws
    /// `editor.selection` (#1174): the session's editor selections, newest first.
    func editorSelections(_ session: SessionID) async throws -> EditorSelections
}

extension FilesServing {
    func readRange(_ session: SessionID, path: String, offset: Int, length: Int) async throws -> FileChunk {
        throw ProtocolError(code: .invalidRequest, message: "Ranged reads aren't available")
    }

    func watch(_ session: SessionID, path: String) async throws -> AsyncStream<FileChange> {
        throw ProtocolError(code: .invalidRequest, message: "File watches aren't available")
    }

    func readableURL(_ session: SessionID, path: String) async throws -> URL {
        throw ProtocolError(code: .invalidRequest, message: "Files aren't available")
    }

    func previewPath(_ session: SessionID, path: String, touchedByCaller: Bool) async throws -> String {
        throw ProtocolError(code: .invalidRequest, message: "File previews aren't available")
    }

    func browserFileURL(_ session: SessionID, path: String) async throws -> String {
        throw ProtocolError(code: .invalidRequest, message: "Local files aren't available")
    }

    func editorOpen(_ params: EditorOpenParams) async throws -> EditorHold {
        throw ProtocolError(code: .invalidRequest, message: "Editing isn't available")
    }

    func editorEdit(_ params: EditorEditParams, holder: UInt64) async throws -> Int {
        throw ProtocolError(code: .invalidRequest, message: "Editing isn't available")
    }

    func editorClose(_ target: EditorBufferTarget, holder: UInt64) async {}

    func editorSaveCopy(_ params: EditorSaveCopyParams, holder: UInt64) async throws {
        throw ProtocolError(code: .invalidRequest, message: "Editing isn't available")
    }
    func editorSelect(_ params: EditorSelectParams, holder: UInt64) async throws {
        throw ProtocolError(code: .invalidRequest, message: "Editing isn't available")
    }

    func editorSelections(_ session: SessionID) async throws -> EditorSelections { EditorSelections(selections: []) }
}

/// `files.list`, `files.read`, `files.search`, `files.subscribe` (#226): one session's workspace, read-only, every path
/// through `Confinement`. Live changes ride the session's `SessionWatches` stream (shared with `DiffService`).
///
/// Listings, per session and folder (`Confinement.normalized`): at most one running and one queued. A caller arriving
/// while one runs joins the queued one (never the running one, whose result may predate a change), which starts when
/// the running one's work returns, not when callers stop waiting: a hung volume parks one thread per folder, however
/// often clients retry or re-list on `files.changed`. Each caller waits under its own deadline from its arrival and
/// stops waiting when cancelled; `check-ignore` gets `checkIgnoreTimeout` (well under it), then nothing is ignored.
actor FileService: FilesServing {
    static let timeoutSeconds = 5.0
    /// Well under a caller's deadline: a slow `check-ignore` falls back to nothing ignored instead of failing the listing.
    static let checkIgnoreTimeout: Duration = .seconds(2)
    static let searchGitTimeout: Duration = .seconds(10)
    static let timeoutMessage = "Reading the workspace took too long. Try again."
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "files")

    struct Workspace: Sendable {
        let root: URL
        let isGit: Bool
    }

    private struct Waiter {
        let continuation: CheckedContinuation<FileListing, any Error>
        let timer: Task<Void, Never>
    }

    /// One folder's running listing (`running`, whose work has started) and the callers for the next one (`queued`).
    private struct Slot {
        let session: SessionID
        let path: String
        var running: [UInt64: Waiter] = [:]
        var queued: [UInt64: Waiter]?
    }

    private let store: StateStore
    private let computer: DiffComputer
    private let timeout: Double
    /// Times each caller's deadline and `read`/`search`'s `Deadline` (tests drive it; `check-ignore` and the search's
    /// `git` keep their runner's).
    private let clock: any Clock<Duration>
    private let checkIgnoreTimeout: Duration
    private let maxListed: Int
    private let lister: @Sendable (URL) throws -> [DirectoryLister.Entry]
    private let reader: @Sendable (URL, String) throws -> FileContent
    private var slots: [String: Slot] = [:]
    private var nextWaiter: UInt64 = 0
    private let sessionWatches: SessionWatches
    private let coalesce: Duration
    private var subscriptions: [SessionID: Watch] = [:]
    private var shuttingDown = false
    private let hub: EventHub?
    /// Follows the hub for archived sessions while the service lives (`followArchives`).
    private var archives: Task<Void, Never>?
    /// The absolute paths a session's agents touched (ADR 0004; the daemon's is `AgentSupervisor.touchedPaths(in:)`).
    private let touched: @Sendable (SessionID) async -> Set<String>
    /// What `~/` in a request expands to.
    private let home: String
    /// `files.watch`'s per-file follows.
    private let followers: FileFollowers
    /// `editor.*`'s buffers (#1168).
    let editors: EditorBuffers

    /// `checkIgnoreTimeout`, `maxListed`, `lister` and `reader` are test seams (slow git, a small cap, a hung volume); the
    /// defaults list through `DirectoryLister.listConfined` (no symlink in any component) and read through `FileReader`.
    init(
        store: StateStore, clock: any Clock<Duration> = ContinuousClock(), computer: DiffComputer = DiffComputer(),
        watches: SessionWatches = SessionWatches(),
        hub: EventHub? = nil, coalesce: Duration = .milliseconds(200), timeout: Double = FileService.timeoutSeconds,
        checkIgnoreTimeout: Duration = FileService.checkIgnoreTimeout, maxListed: Int = FileListing.maxEntries,
        lister: @escaping @Sendable (URL) throws -> [DirectoryLister.Entry] = { try DirectoryLister().listConfined($0) },
        reader: @escaping @Sendable (URL, String) throws -> FileContent = { try FileReader.content(at: $0, path: $1) },
        touched: @escaping @Sendable (SessionID) async -> Set<String> = { _ in [] },
        home: String = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false),
        followers: FileFollowers = FileFollowers(), editors: EditorBuffers = EditorBuffers()
    ) {
        self.editors = editors
        self.touched = touched
        self.home = home
        self.followers = followers
        self.maxListed = maxListed
        self.store = store
        self.computer = computer
        self.sessionWatches = watches
        self.coalesce = coalesce
        self.hub = hub
        self.timeout = timeout
        self.clock = clock
        self.checkIgnoreTimeout = checkIgnoreTimeout
        self.lister = lister
        self.reader = reader
    }

    // MARK: List

    func list(_ sessionID: SessionID, path: String) async throws -> FileListing {
        try await list(sessionID, path: path, timeout: timeout)
    }

    /// `timeout` per call is a test seam (a short deadline for one caller, a long one for the next).
    func list(_ sessionID: SessionID, path rawPath: String, timeout: Double) async throws -> FileListing {
        let path = Confinement.normalized(rawPath)
        let key = Self.key(sessionID, path)
        let id = nextWaiter
        nextWaiter += 1
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await wait(key, id, session: sessionID, path: path, timeout: timeout)
        } onCancel: {
            Task { await self.expire(key, id, with: CancellationError()) }
        }
    }

    /// Joins (or starts) `key`'s listing as waiter `id`.
    private func wait(_ key: String, _ id: UInt64, session sessionID: SessionID, path: String, timeout: Double) async throws -> FileListing {
        try await withCheckedThrowingContinuation { continuation in
            let clock = clock
            let timer = Task {
                do { try await clock.sleep(for: .seconds(timeout)) } catch { return }
                self.expire(key, id, with: ProtocolError(code: .internalError, message: Self.timeoutMessage))
            }
            let waiter = Waiter(continuation: continuation, timer: timer)
            if var slot = slots[key] {
                var queued = slot.queued ?? [:]
                queued[id] = waiter
                slot.queued = queued
                slots[key] = slot
            } else {
                var slot = Slot(session: sessionID, path: path)
                slot.running[id] = waiter
                slots[key] = slot
                start(key)
            }
        }
    }

    /// Callers waiting for `path`'s running and queued listings (test hook: a caller has joined).
    func waiting(_ sessionID: SessionID, path: String) -> Int {
        guard let slot = slots[Self.key(sessionID, Confinement.normalized(path))] else { return 0 }
        return slot.running.count + (slot.queued?.count ?? 0)
    }

    private static func key(_ sessionID: SessionID, _ path: String) -> String { "\(sessionID)\u{0}\(path)" }

    private func start(_ key: String) {
        guard let slot = slots[key] else { return }
        let (session, path) = (slot.session, slot.path)
        Task {
            let result: Result<FileListing, any Error>
            do { result = .success(try await self.listNow(session, path: path)) } catch { result = .failure(error) }
            self.finish(key, result)
        }
    }

    /// The running listing's work returned: answer whoever still waits, then start the queued one if anyone waits for it.
    private func finish(_ key: String, _ result: Result<FileListing, any Error>) {
        guard var slot = slots[key] else { return }
        for waiter in slot.running.values {
            waiter.timer.cancel()
            waiter.continuation.resume(with: result)
        }
        guard let queued = slot.queued, !queued.isEmpty else {
            slots[key] = nil
            return
        }
        slot.running = queued
        slot.queued = nil
        slots[key] = slot
        start(key)
    }

    /// A caller's deadline passed or it was cancelled: it stops waiting (answered `error`); the work it waits for (running
    /// or queued) is left alone. No-op once answered.
    private func expire(_ key: String, _ id: UInt64, with error: any Error) {
        guard var slot = slots[key] else { return }
        let waiter = slot.running.removeValue(forKey: id) ?? slot.queued?.removeValue(forKey: id)
        slots[key] = slot
        waiter?.timer.cancel()
        waiter?.continuation.resume(throwing: error)
    }

    /// Sorted, then capped at `maxListed` (folders first, so a huge folder still shows its subfolders); `check-ignore`
    /// asks only about the entries kept.
    private func listNow(_ sessionID: SessionID, path: String) async throws -> FileListing {
        let workspace = try await resolve(sessionID)
        let lister = self.lister
        let all = try await BlockingIO.run {
            let url = try Confinement.resolve(relative: path, in: workspace.root)
            return try lister(url).filter { $0.name != ".git" }.map { entry in
                let kind: FileEntry.Kind = entry.isSymlink ? .symlink : entry.isDirectory ? .dir : .file
                return FileEntry(name: entry.name, kind: kind, size: kind == .file ? entry.size : nil)
            }
        }
        var entries = Self.sorted(all)
        let truncated = entries.count > maxListed
        if truncated { entries.removeSubrange(maxListed...) }
        if workspace.isGit {
            let ignored = await ignoredNames(entries, in: path, root: workspace.root)
            for index in entries.indices where ignored.contains(entries[index].name) { entries[index].ignored = true }
        }
        return FileListing(entries: entries, truncated: truncated ? true : nil)
    }

    /// Folders first, then everything else, each in Finder order.
    static func sorted(_ entries: [FileEntry]) -> [FileEntry] {
        entries.sorted { lhs, rhs in
            if (lhs.kind == .dir) != (rhs.kind == .dir) { return lhs.kind == .dir }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// One `git check-ignore --stdin -z` for the folder's entries (folders with a trailing `/`, so `build/` rules match).
    /// Exit status 1 = nothing ignored; any other failure (a folder inside a submodule) = nothing ignored.
    private func ignoredNames(_ entries: [FileEntry], in dir: String, root: URL) async -> Set<String> {
        guard !entries.isEmpty else { return [] }
        let prefix = dir.isEmpty ? "" : dir + "/"
        let input = entries.map { prefix + $0.name + ($0.kind == .dir ? "/" : "") + "\0" }.joined()
        do {
            let output = try await computer.git.run(
                DiffComputer.readOnly + ["check-ignore", "--stdin", "-z"], in: root, input: Data(input.utf8), timeout: checkIgnoreTimeout
            )
            return Self.ignoredNames(fromCheckIgnore: output, prefix: prefix)
        } catch let error as GitError where error.status == 1 {
            return []
        } catch let error as GitError where error.status == 128 {
            // Expected inside a submodule (the superproject's check-ignore refuses its paths).
            Self.logger.debug("check-ignore exited 128 in \(root.path, privacy: .public): \(error.stderr, privacy: .public)")
            return []
        } catch {
            Self.logger.error("check-ignore failed in \(root.path, privacy: .public): \(String(describing: error), privacy: .public)")
            return []
        }
    }

    static func ignoredNames(fromCheckIgnore output: String, prefix: String) -> Set<String> {
        Set(output.split(separator: "\0").map { path in
            var name = String(path.dropFirst(prefix.count))
            if name.hasSuffix("/") { name.removeLast() }
            return name
        })
    }

    // MARK: Read

    func read(_ sessionID: SessionID, path: String) async throws -> FileContent {
        let reader = self.reader
        return try await explaining(path) {
            let target = try await readTarget(sessionID, path: path)
            return try await Deadline.run(seconds: timeout, timeoutMessage: Self.timeoutMessage, clock: clock) { try reader(try target(), path) }
        }
    }

    func readRange(_ sessionID: SessionID, path: String, offset: Int, length: Int) async throws -> FileChunk {
        try await explaining(path) {
            let target = try await readTarget(sessionID, path: path)
            return try await Deadline.run(seconds: timeout, timeoutMessage: Self.timeoutMessage, clock: clock) {
                try FileReader.range(at: try target(), path: path, offset: offset, length: length)
            }
        }
    }

    // MARK: Watch

    func watch(_ sessionID: SessionID, path: String) async throws -> AsyncStream<FileChange> {
        guard !shuttingDown else { throw ProtocolError(code: .internalError, message: "percolatord is shutting down") }
        let url = try await explaining(path) { try await readable(sessionID, path: path) }
        followArchives()
        let events = await followers.follow(url, session: sessionID)
        // Archived between `readable`'s check and the follow (which `followArchives` would have missed): end it now.
        if await store.session(sessionID).map({ $0.status == .archived }) ?? true { await followers.end(session: sessionID) }
        return events
    }

    // MARK: Edit (#1168, ADR 0038)

    func editorOpen(_ params: EditorOpenParams) async throws -> EditorHold {
        guard !shuttingDown else { throw ProtocolError(code: .internalError, message: "percolatord is shutting down") }
        let (timeout, clock, path) = (timeout, clock, params.path)
        let hold = try await explaining(path) {
            let target = try await editTarget(params.sessionID, path: path)
            followArchives()
            // The first read under the same deadline as `files.read` (a hung volume, an unanswered privacy prompt).
            return try await editors.open(
                session: params.sessionID, url: target.url, path: path, inside: target.inside, unlock: params.unlock == true,
                load: { try await Deadline.run(seconds: timeout, timeoutMessage: Self.timeoutMessage, clock: clock) { try EditorDisk.read(target.url, path: path) } }
            )
        }
        // Archived between the scope check and the open (which `followArchives` would have missed): end it now.
        if await store.session(params.sessionID).map({ $0.status == .archived }) ?? true { await editors.end(session: params.sessionID) }
        return hold
    }

    func editorEdit(_ params: EditorEditParams, holder: UInt64) async throws -> Int {
        try await editors.edit(params, holder: holder)
    }

    func editorClose(_ target: EditorBufferTarget, holder: UInt64) async {
        await editors.close(target, holder: holder)
    }

    /// `editor.saveCopy` (#1175): the held buffer's text to `params.path`, workspace-relative only. The folder goes through
    /// `Confinement` (a link out of the workspace is refused); the name itself is never resolved, so a symlink there is
    /// refused by the write's `O_NOFOLLOW_ANY`, never written through.
    func editorSaveCopy(_ params: EditorSaveCopyParams, holder: UInt64) async throws {
        guard !shuttingDown else { throw ProtocolError(code: .internalError, message: "percolatord is shutting down") }
        let path = params.path
        // The folder's NUL is `Confinement`'s; the name's would cut the C path short (`a\0b` writing `a`).
        guard !path.contains("\0") else { throw ProtocolError(code: .invalidRequest, message: "A path can't contain NUL") }
        // `~/…` reads as the host's home elsewhere (previews); a copy never goes there.
        guard !path.hasPrefix("~/") else { throw ProtocolError(code: .outsideWorkspace, message: Self.copyOutsideMessage) }
        var components = path.split(separator: "/").filter { $0 != "." }.map(String.init)
        guard let name = components.popLast(), name != ".." else {
            throw ProtocolError(code: path.contains("..") ? .outsideWorkspace : .invalidRequest, message: "Name the copy")
        }
        let source = try await editors.copySource(EditorBufferTarget(sessionID: params.sessionID, bufferID: params.bufferID), holder: holder)
        let root = try await resolve(params.sessionID).root
        let folder = components.joined(separator: "/")
        let (timeout, clock, replace) = (timeout, clock, params.replace == true)
        try await explaining(path) {
            try await Deadline.run(seconds: timeout, timeoutMessage: Self.timeoutMessage, clock: clock) {
                let parent: URL
                do {
                    // A leading `/` or any `..` is refused here (`outsideWorkspace`, never echoing the path).
                    parent = try Confinement.resolve(relative: path.hasPrefix("/") ? path : folder, in: root)
                } catch let error as ProtocolError where error.code == .outsideWorkspace {
                    throw ProtocolError(code: .outsideWorkspace, message: Self.copyOutsideMessage)
                }
                try EditorDisk.writeCopy(parent.appending(path: name, directoryHint: .notDirectory), text: source.text, bom: source.bom, replace: replace, path: path)
            }
        }
    }

    private static let copyOutsideMessage = "A copy is saved inside this session's workspace"
    func editorSelect(_ params: EditorSelectParams, holder: UInt64) async throws {
        try await editors.select(params, holder: holder)
    }

    /// Unknown session `notFound`, archived `invalidRequest` (as `files.read`).
    func editorSelections(_ session: SessionID) async throws -> EditorSelections {
        _ = try await resolve(session)
        return await editors.selections(session: session)
    }

    /// `readable`'s URL, and whether it is inside the workspace (outside: read-only until unlocked). A file whose own name
    /// is a symlink (`lstat` on the name as written, parent folders canonical) is refused: its target is edited by opening
    /// the target. Symlinked folders on the way are fine.
    private func editTarget(_ sessionID: SessionID, path: String) async throws -> (url: URL, inside: Bool) {
        let root = try await resolve(sessionID).root
        let home = self.home
        let lexical: String, inside: Bool
        if path.hasPrefix("/") || path.hasPrefix("~/") {
            let absolute = try await Deadline.run(seconds: timeout, timeoutMessage: Self.timeoutMessage, clock: clock) {
                try Confinement.resolve(absolute: path, in: root, home: home)
            }
            (lexical, inside) = (absolute.lexical, absolute.inside)
        } else {
            (lexical, inside) = (root.path(percentEncoded: false) + "/" + Confinement.normalized(path), true)
        }
        let url = try await readable(sessionID, path: path)
        let isLink = try await Deadline.run(seconds: timeout, timeoutMessage: Self.timeoutMessage, clock: clock) {
            var info = stat()
            return lstat(Confinement.parentCanonicalized(lexical).path(percentEncoded: false), &info) == 0 && info.st_mode & S_IFMT == S_IFLNK
        }
        guard !isLink else {
            throw ProtocolError(code: .invalidRequest, message: "A symlink can't be edited; open the file it points to")
        }
        return (url, inside)
    }

    // MARK: Read scope (ADR 0004)

    /// The URL `path` names, if this session may read it: workspace-relative (`Confinement`), or absolute / `~/…` and
    /// inside the workspace, or one of the paths the session's agents touched (`touched`), compared as written (standardized)
    /// and canonically (`/tmp` = `/private/tmp`). Anything else is `outsideWorkspace`, never echoing the path. The URL is
    /// canonical; readers still open it with `O_NOFOLLOW_ANY`. `alsoTouched`: `path` itself counts as touched (only
    /// `previewPath`'s `touchedByCaller`).
    func readable(_ sessionID: SessionID, path: String, alsoTouched: Bool = false) async throws -> URL {
        let target = try await readTarget(sessionID, path: path, alsoTouched: alsoTouched)
        return try await Deadline.run(seconds: timeout, timeoutMessage: Self.timeoutMessage, clock: clock) { try target() }
    }

    /// `preview.open` (#475): `path` checked by the read scope (`readable`), as a preview tab stores it, so one file has one
    /// tab however it is spelled: a workspace file workspace-relative (`a.md`, `./a.md` and `<root>/a.md` alike), anything
    /// else its absolute path with the folder canonicalized (`/tmp/a` and `/private/tmp/a` alike; the stored form is still
    /// readable: `readTarget` matches it canonically). The workspace root itself `invalidRequest`.
    /// `touchedByCaller` (#478): the request is an agent's own `workspace_open kind:file` call, which touches `path` (ADR
    /// 0004); counted here so the open never races the transcript line carrying that call, which then keeps it touched.
    func readableURL(_ sessionID: SessionID, path: String) async throws -> URL {
        try await explaining(path) { try await readable(sessionID, path: path) }
    }

    func previewPath(_ sessionID: SessionID, path: String, touchedByCaller: Bool = false) async throws -> String {
        try await explaining(path) {
            _ = try await readable(sessionID, path: path, alsoTouched: touchedByCaller)
            let stored: String
            if path.hasPrefix("/") || path.hasPrefix("~/") {
                let root = try await resolve(sessionID).root
                let home = self.home
                stored = try await Deadline.run(seconds: timeout, timeoutMessage: Self.timeoutMessage, clock: clock) {
                    let absolute = try Confinement.resolve(absolute: path, in: root, home: home)
                    guard absolute.inside else { return absolute.url.path(percentEncoded: false) }
                    return absolute.url.pathComponents.dropFirst(root.canonicalized.pathComponents.count).joined(separator: "/")
                }
            } else {
                stored = Confinement.normalized(path)
            }
            guard !stored.isEmpty else {
                throw ProtocolError(code: .invalidRequest, message: "Only a file can be previewed")
            }
            return stored
        }
    }

    /// `browser.open` `path` (ADR 0022): the `file://` URL of an existing regular file. Workspace-relative paths are confined
    /// (`Confinement`); absolute and `~/…` paths are taken as written, with no read scope: a browser tab shows any local
    /// file its session's agents or the person name. Missing `notFound`; not a regular file, empty or NUL `invalidRequest`.
    func browserFileURL(_ sessionID: SessionID, path: String) async throws -> String {
        guard !path.isEmpty, !path.contains("\0") else {
            throw ProtocolError(code: .invalidRequest, message: "A browser tab needs a file path")
        }
        let root = try await resolve(sessionID).root
        let home = self.home
        return try await explaining(path) {
            try await Deadline.run(seconds: timeout, timeoutMessage: Self.timeoutMessage, clock: clock) {
                let url: URL
                if path.hasPrefix("/") {
                    url = URL(filePath: path)
                } else if path.hasPrefix("~/") {
                    url = URL(filePath: home + path.dropFirst())
                } else {
                    url = try Confinement.resolve(relative: path, in: root)
                }
                var info = stat()
                guard stat(url.path(percentEncoded: false), &info) == 0 else {
                    if errno == ENOENT || errno == ENOTDIR || errno == ELOOP {
                        throw ProtocolError(code: .notFound, message: "No file at \(path)")
                    }
                    if errno == EACCES || errno == EPERM {
                        throw ProtocolError(code: .permissionDenied, message: "Can't open \(path)")
                    }
                    throw ProtocolError(code: .internalError, message: "Can't open \(path): \(String(cString: strerror(errno)))")
                }
                guard info.st_mode & S_IFMT == S_IFREG else {
                    throw ProtocolError(code: .invalidRequest, message: "Only a file opens in a browser tab")
                }
                return url.absoluteString
            }
        }
    }

    /// `readable`'s answer as work for the caller's own deadline (canonicalizing a workspace path can stall on a hung
    /// volume, so it runs inside the read's one deadline). An absolute path is checked here, under deadlines of its own.
    private func readTarget(_ sessionID: SessionID, path: String, alsoTouched: Bool = false) async throws -> @Sendable () throws -> URL {
        let workspace = try await resolve(sessionID)
        guard path.hasPrefix("/") || path.hasPrefix("~/") else {
            return { try Confinement.resolve(relative: path, in: workspace.root) }
        }
        let home = self.home
        let absolute = try await Deadline.run(seconds: timeout, timeoutMessage: Self.timeoutMessage, clock: clock) {
            try Confinement.resolve(absolute: path, in: workspace.root, home: home)
        }
        let url = absolute.url
        if absolute.inside { return { url } }
        var touched = await touched(sessionID)
        if alsoTouched, let own = TouchedPaths.normalized(path, home: home) { touched.insert(own) }
        if touched.contains(absolute.lexical) { return { url } }
        // Spelled another way (`/tmp` vs `/private/tmp`): compare folders canonically, only for touched paths with the same
        // file name, never canonicalizing one macOS guards with a privacy prompt (that would prompt on the host's screen).
        let name = url.lastPathComponent
        let candidates = touched.filter { URL(filePath: $0).lastPathComponent == name && !HostBrowser.isPrivacyProtected($0, home: home) }
        guard !candidates.isEmpty else { throw Confinement.outsideError }
        let allowed = try await Deadline.run(seconds: timeout, timeoutMessage: Self.timeoutMessage, clock: clock) {
            candidates.contains { Confinement.parentCanonicalized($0).path(percentEncoded: false) == url.path(percentEncoded: false) }
        }
        guard allowed else { throw Confinement.outsideError }
        return { url }
    }

    /// A permission denial or timeout on a path macOS guards with a privacy prompt (Downloads, Documents, …) says macOS
    /// needs permission, as `host.browse` does.
    private func explaining<T: Sendable>(_ path: String, _ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch let error as ProtocolError
            where error.code == .permissionDenied || (error.code == .internalError && error.message == Self.timeoutMessage) {
            let expanded = path.hasPrefix("~/") ? home + path.dropFirst() : path
            guard path.hasPrefix("/") || path.hasPrefix("~/"), HostBrowser.isPrivacyProtected(expanded, home: home) else { throw error }
            throw ProtocolError(code: .permissionDenied, message: Self.privacyMessage)
        }
    }

    static let privacyMessage = "macOS needs permission for Percolator to open this file."

    /// Whether `work` finished within `timeout`; past it the caller goes on and `work` finishes on its own.
    static func finishes(_ work: Task<Void, Never>, within timeout: Duration, clock: any Clock<Duration>) async -> Bool {
        let waiter = Mutex<CheckedContinuation<Bool, Never>?>(nil)
        let timer = Mutex<Task<Void, Never>?>(nil)
        return await withCheckedContinuation { continuation in
            waiter.withLock { $0 = continuation }
            timer.withLock {
                $0 = Task {
                    do { try await clock.sleep(for: timeout) } catch { return }
                    waiter.withLock { $0.take() }?.resume(returning: false)
                }
            }
            Task {
                await work.value
                timer.withLock { $0 }?.cancel()
                waiter.withLock { $0.take() }?.resume(returning: true)
            }
        }
    }

    // MARK: Search

    func search(_ sessionID: SessionID, query: String) async throws -> FileSearchResult {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return FileSearchResult(paths: [], truncated: false) }
        let workspace = try await resolve(sessionID)
        let root = workspace.root
        let candidates: [String]
        if workspace.isGit {
            do {
                let output = try await computer.git.run(
                    DiffComputer.readOnly + ["ls-files", "-co", "--exclude-standard", "-z"], in: root, timeout: Self.searchGitTimeout
                )
                // `-c` lists an unmerged path once per stage: dedupe. Folders (`dir/` for an untracked nested repo) are
                // never results.
                var seenPaths = Set<Substring>()
                candidates = output.split(separator: "\0").filter { !$0.hasSuffix("/") && seenPaths.insert($0).inserted }.map(String.init)
            } catch is CommandTimedOut {
                throw ProtocolError(code: .internalError, message: "Searching the workspace took too long. Try again.")
            } catch let error as GitError {
                throw ProtocolError(code: .gitFailed, message: error.description)
            }
        } else {
            candidates = try await Deadline.run(seconds: timeout, timeoutMessage: Self.timeoutMessage, clock: clock) {
                FileSearch.walk(root, limit: FileSearch.maxWalkEntries)
            }
        }
        return try await Deadline.run(seconds: timeout, timeoutMessage: Self.timeoutMessage, clock: clock) {
            // Tracked files deleted from the working tree are still in the index: only what is on disk counts.
            var matches: [String] = []
            // A tier is sorted only when reached; later tiers stay unsorted once the cap is exceeded. A submodule's gitlink
            // is a directory on disk: never a result.
            for tier in FileSearch.tiers(candidates, query: trimmed) where matches.count <= FileSearchResult.maxPaths {
                for path in FileSearch.sorted(tier) {
                    var info = stat()
                    guard lstat(root.appending(path: path).path, &info) == 0, (info.st_mode & S_IFMT) != S_IFDIR else { continue }
                    matches.append(path)
                    if matches.count > FileSearchResult.maxPaths { break }
                }
            }
            return FileSearchResult(paths: Array(matches.prefix(FileSearchResult.maxPaths)), truncated: matches.count > FileSearchResult.maxPaths)
        }
    }

    // MARK: Subscribe

    static let maxDirsPerBatch = 2_000

    /// One followed session: its `SessionWatches` listener, subscribers and the folders changed since the last batch.
    private final class Watch {
        /// Canonical workspace root, as FSEvents reports paths.
        let root: String
        var token: UUID?
        var subscribers: [UUID: AsyncStream<FilesChanged>.Continuation] = [:]
        var pending: Set<String> = []
        /// The next batch is `overflow`: a rescan event, or more than `maxDirsPerBatch` folders (`pending` then stays empty).
        var overflowed = false
        var flush: Task<Void, Never>?
        var batches = 0

        init(root: String) {
            self.root = root
        }
    }

    func subscribe(_ sessionID: SessionID) async throws -> AsyncStream<FilesChanged> {
        guard !shuttingDown else { throw ProtocolError(code: .internalError, message: "percolatord is shutting down") }
        let workspace = try await resolve(sessionID)
        if subscriptions[sessionID] == nil {
            // The same git dirs as `DiffService`, whichever of the two starts the session's shared stream.
            let (gitDirs, sharedGitDirs) = workspace.isGit ? await computer.externalGitDirs(of: workspace.root) : ([], [])
            // Another subscriber may have created the watch meanwhile.
            if subscriptions[sessionID] == nil, !shuttingDown {
                let watch = Watch(root: workspace.root.canonicalized.path)
                subscriptions[sessionID] = watch
                watch.token = sessionWatches.acquire(
                    sessionID, root: workspace.root, gitDirs: gitDirs, sharedGitDirs: sharedGitDirs
                ) { [weak self] events in
                    Task { await self?.changed(sessionID, events: events) }
                }
                followArchives()
            }
        }
        // `.accepted` (and so the client's listing) only once the stream runs.
        await sessionWatches.ready(sessionID)
        guard let watch = subscriptions[sessionID] else { throw ProtocolError(code: .internalError, message: "percolatord is shutting down") }
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: FilesChanged.self, bufferingPolicy: .bufferingNewest(16))
        watch.subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.drop(id, from: sessionID) }
        }
        return stream
    }

    /// Workspace-relative folders whose listing the changed `paths` may have changed: each path's parent (the root itself
    /// = `""`). Paths outside `root` (a linked worktree's git dirs) and inside any `.git` are dropped.
    static func dirs(for paths: [String], root: String) -> Set<String> {
        var dirs = Set<String>()
        for raw in paths {
            let path = raw.count > 1 && raw.hasSuffix("/") ? String(raw.dropLast()) : raw
            guard path == root || path.hasPrefix(root + "/") else { continue }
            let components = path == root ? [] : path.dropFirst(root.count + 1).split(separator: "/")
            guard !components.contains(".git") else { continue }
            dirs.insert(components.dropLast().joined(separator: "/"))
        }
        return dirs
    }

    private func changed(_ sessionID: SessionID, events: FileEvents) {
        guard let watch = subscriptions[sessionID] else { return }
        // A rescan (FSEvents coalesced or lost events under some folder) can't be pinned to folders: re-list everything.
        if events.rescan { watch.overflowed = true }
        if !watch.overflowed {
            for dir in Self.dirs(for: events.paths, root: watch.root) {
                watch.pending.insert(dir)
                if watch.pending.count > Self.maxDirsPerBatch {
                    watch.overflowed = true
                    break
                }
            }
        }
        if watch.overflowed { watch.pending = [] }
        guard watch.flush == nil, watch.overflowed || !watch.pending.isEmpty else { return }
        let delay = coalesce
        watch.flush = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.flush(sessionID)
        }
    }

    /// Sends the folders gathered over one `coalesce` window. A change landing while this awaits the store starts the next
    /// window (`flush` is already nil) and its folders may go out in this batch; that next one then sends nothing.
    private func flush(_ sessionID: SessionID) async {
        guard let watch = subscriptions[sessionID] else { return }
        watch.flush = nil
        // An archived or deleted session's workspace may be gone: end its streams instead of reporting into it.
        let current = await store.session(sessionID)
        guard subscriptions[sessionID] === watch else { return }
        if current == nil || current?.status == .archived {
            end(sessionID)
            return
        }
        let dirs = watch.pending.sorted()
        let overflowed = watch.overflowed
        watch.pending = []
        watch.overflowed = false
        guard overflowed || !dirs.isEmpty else { return }
        let change = overflowed
            ? FilesChanged(sessionID: sessionID, dirs: [], overflow: true)
            : FilesChanged(sessionID: sessionID, dirs: dirs)
        watch.batches += 1
        for continuation in watch.subscribers.values {
            // A dropped batch is unknown change: tell that subscriber to re-list everything.
            if case .dropped = continuation.yield(change) {
                continuation.yield(FilesChanged(sessionID: sessionID, dirs: [], overflow: true))
            }
        }
    }

    private func drop(_ id: UUID, from sessionID: SessionID) {
        guard let watch = subscriptions[sessionID] else { return }
        watch.subscribers[id] = nil
        guard watch.subscribers.isEmpty else { return }
        watch.flush?.cancel()
        if let token = watch.token { sessionWatches.release(sessionID, token: token) }
        subscriptions[sessionID] = nil
    }

    /// Releases the session's watch and finishes its subscribers' streams.
    private func end(_ sessionID: SessionID) {
        guard let watch = subscriptions.removeValue(forKey: sessionID) else { return }
        watch.flush?.cancel()
        if let token = watch.token { sessionWatches.release(sessionID, token: token) }
        for continuation in watch.subscribers.values { continuation.finish() }
    }

    /// Sessions with a live watch (for tests).
    func watchCount() -> Int { subscriptions.count }

    /// Batches the session's watch has sent (for tests).
    func batchesSent(_ sessionID: SessionID) -> Int { subscriptions[sessionID]?.batches ?? 0 }

    /// Folders waiting for the next batch (for tests: capped at `maxDirsPerBatch`).
    func pendingCount(_ sessionID: SessionID) -> Int { subscriptions[sessionID]?.pending.count ?? 0 }

    /// Ends a followed session's streams as soon as the hub says it was archived (or the hub cut this follower off and the
    /// store says so), not on its next file change. Started with the first watch; without a hub only `flush` checks.
    private func followArchives() {
        guard archives == nil, let hub else { return }
        // Subscribed here, not in the task: an archive right after this call must not slip past.
        let first = hub.subscribe()
        archives = Task { [weak self] in
            var events = first
            while !Task.isCancelled {
                for await event in events {
                    if case let .sessionUpserted(session) = event.event, session.status == .archived {
                        await self?.endIfFollowed(session.id)
                    } else if case let .sessionRemoved(removed) = event.event {
                        await self?.endIfFollowed(removed.sessionID)
                    }
                }
                guard !Task.isCancelled, self != nil else { return }
                // Overflowed: an archive may have been missed.
                events = hub.subscribe()
                await self?.endArchivedOrGone()
            }
        }
    }

    private func endIfFollowed(_ sessionID: SessionID) async {
        if subscriptions[sessionID] != nil { end(sessionID) }
        await followers.end(session: sessionID)
        await editors.end(session: sessionID)
    }

    private func endArchivedOrGone() async {
        for sessionID in Set(subscriptions.keys).union(await followers.sessions()).union(await editors.sessions()) {
            let current = await store.session(sessionID)
            if current == nil || current?.status == .archived { await endIfFollowed(sessionID) }
        }
    }

    func shutdown() async {
        shuttingDown = true
        // Unsaved edits reach disk before anything else stops (drain), within the deadline: a write stuck on a hung volume
        // is left to finish on its own thread instead of holding the daemon's stop.
        let editors = editors
        if await !Self.finishes(Task { await editors.shutdown() }, within: .seconds(timeout), clock: clock) {
            Self.logger.error("Saving open editor buffers timed out at shutdown")
        }
        archives?.cancel()
        archives = nil
        for sessionID in Array(subscriptions.keys) { end(sessionID) }
        await followers.shutdown()
    }

    // MARK: Lookup

    func resolve(_ id: SessionID) async throws -> Workspace {
        guard let session = await store.session(id), let project = await store.project(session.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such session \(id)")
        }
        guard session.status != .archived else {
            throw ProtocolError(code: .invalidRequest, message: "\(session.name) is archived")
        }
        return Workspace(root: session.workspace(in: project), isGit: project.isGitRepository)
    }
}
