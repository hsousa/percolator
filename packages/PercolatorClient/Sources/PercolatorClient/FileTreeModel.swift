import Foundation
import Observation
import PercolatorProtocol

/// One window's Files tab over a shared `FilesSession` (#226): which folders are expanded, the selected path and its
/// preview, the filter's search, and the diff's status marks. Expansion and selection persist through `onStateChange`
/// (`ClientSceneState.files`). Never touches the filesystem: everything shown is the daemon's.
@MainActor @Observable
public final class FileTreeModel {
    /// A file's status in the session's diff, one per `DiffFileStatus` (#1452: Files and the diff tab show one mark).
    public enum Mark: String, Sendable {
        case added = "A", modified = "M", deleted = "D", renamed = "R", untracked = "U"
    }

    public struct Row: Equatable, Identifiable, Sendable {
        public var id: String { path }
        public let path: String
        public let name: String
        public let depth: Int
        public let kind: FileEntry.Kind
        public let size: Int64?
        public let ignored: Bool
        public let isExpanded: Bool
        /// An expanded folder whose listing hasn't arrived.
        public let isLoading: Bool
        /// An expanded folder the daemon couldn't list (first listing), or whose newest re-list failed (its old
        /// children still show). `retry` lists it again.
        public let failure: String?
        public let mark: Mark?
        /// Deleted in the session's diff: not on disk, shown so the change is visible.
        public let isDeleted: Bool
        /// Not an entry: the last row of a folder the daemon listed only part of (`FilesSession.truncated`); never
        /// selectable. Its `path` is `FileTreeModel.truncationNotePath(<folder>)`, `name` empty.
        public let isTruncationNote: Bool

        public init(
            path: String, name: String, depth: Int, kind: FileEntry.Kind, size: Int64?, ignored: Bool, isExpanded: Bool, isLoading: Bool,
            failure: String?, mark: Mark?, isDeleted: Bool, isTruncationNote: Bool = false
        ) {
            self.isTruncationNote = isTruncationNote
            self.path = path
            self.name = name
            self.depth = depth
            self.kind = kind
            self.size = size
            self.ignored = ignored
            self.isExpanded = isExpanded
            self.isLoading = isLoading
            self.failure = failure
            self.mark = mark
            self.isDeleted = isDeleted
        }
    }

    public enum Preview: Equatable, Sendable {
        case none
        case loading(path: String)
        case content(path: String, FileContent)
        /// Gone from disk (stays selected; previews again if re-created).
        case removed(path: String)
        /// Gone from disk and deleted in the session's diff.
        case deleted(path: String)
        /// A listed symlink whose target doesn't exist (the read answered `notFound`; the link itself is still there).
        case brokenLink(path: String)
        case failed(path: String, code: ProtocolError.Code?, message: String)
    }

    public let files: FilesSession
    /// Expanded folders, visible or not: collapsing a folder keeps its expanded descendants for when it opens again.
    public private(set) var expanded: Set<String>
    /// The selected file (link and ghost rows included), never a folder: `preview` is about it.
    public private(set) var selection: String?
    public private(set) var preview: Preview = .none
    public private(set) var marks: [String: Mark] = [:]
    /// The newest answer for the current (trimmed, non-blank) filter; nil while the filter is blank.
    public private(set) var results: FileSearchResult?
    public private(set) var searchError: String?
    /// A search for the current filter is waiting out the debounce or in flight.
    public private(set) var isSearching = false
    public var filter: String = "" {
        didSet { if filter != oldValue { scheduleSearch() } }
    }

    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private let onStateChange: @MainActor (FilesViewState) -> Void
    @ObservationIgnored private var persisted: FilesViewState
    @ObservationIgnored private var token: UUID?
    /// Bumped by `start` and `stop`: a phase watch or task from an earlier run does nothing.
    @ObservationIgnored private var run = 0
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    /// The newest preview request: an answer is applied only while its request is still the newest.
    @ObservationIgnored private var readID = 0
    /// The preview's read was cut by a lost (or not yet open) connection: read again on the next listing.
    @ObservationIgnored private var readAwaitsConnection = false
    /// Likewise for the filter's search.
    @ObservationIgnored private var searchAwaitsConnection = false
    /// Diff-deleted paths by parent folder, Finder-sorted (the ghost rows), rebuilt by `apply(diff:)`.
    @ObservationIgnored private var deletedByParent: [String: [String]] = [:]

    public init(
        files: FilesSession, state: FilesViewState = FilesViewState(), debounce: Duration = .milliseconds(250),
        onStateChange: @escaping @MainActor (FilesViewState) -> Void = { _ in }
    ) {
        self.files = files
        expanded = Set(state.expanded)
        // A restored folder (saved before folders stopped being selectable) is dropped once listed as one (`loadPreview`).
        selection = state.selected
        persisted = state
        self.debounce = debounce
        self.onStateChange = onStateChange
    }

    /// Follows the session's changes, loads the root and the restored folders that show (parents first; one gone from
    /// its parent's listing, or answering `notFound`, is dropped) and previews the restored selection.
    public func start() async {
        guard token == nil else { return }
        run += 1
        token = files.observe { [weak self] change in self?.handle(change) }
        followPhase(run)
        scheduleSearch()
        await reveal("")
        await loadPreview(quietly: false)
    }

    /// Detaches from the session: no change, read or search answer is applied after this. Folder loads still in flight
    /// are left to finish (never cancelled): another window may be waiting on the same shared `FilesSession` load.
    public func stop() {
        if let token { files.unobserve(token) }
        token = nil
        run += 1
        readID += 1
        readAwaitsConnection = false
        searchAwaitsConnection = false
        searchTask?.cancel()
        searchTask = nil
        isSearching = false
    }

    // MARK: Tree

    /// The loaded listings flattened through `expanded`, with ghost rows for diff-deleted files of a loaded folder.
    public var rows: [Row] {
        var result: [Row] = []
        append("", depth: 0, into: &result)
        return result
    }

    /// The root's listing failed (first listing, or the newest re-list); `retry("")` lists it again.
    public var rootFailure: String? { failure(of: "") }

    private func append(_ dir: String, depth: Int, into result: inout [Row]) {
        guard case .loaded(let entries) = files.listings[dir] else { return }
        var ghosts = deletedByParent[dir] ?? []
        if !ghosts.isEmpty {
            let names = Set(entries.map(\.name))
            ghosts.removeAll { names.contains(FilesSession.name(of: $0)) }
        }
        for entry in entries {
            let path = Self.join(dir, entry.name)
            let isOpen = entry.kind == .dir && expanded.contains(path)
            result.append(Row(
                path: path, name: entry.name, depth: depth, kind: entry.kind, size: entry.size, ignored: entry.ignored, isExpanded: isOpen,
                isLoading: isOpen && files.listings[path] == nil, failure: isOpen ? failure(of: path) : nil, mark: marks[path], isDeleted: false
            ))
            if isOpen { append(path, depth: depth + 1, into: &result) }
        }
        for path in ghosts {
            result.append(Row(
                path: path, name: FilesSession.name(of: path), depth: depth, kind: .file, size: nil, ignored: false, isExpanded: false,
                isLoading: false, failure: nil, mark: .deleted, isDeleted: true
            ))
        }
        if files.truncated.contains(dir) {
            result.append(Row(
                path: Self.truncationNotePath(dir), name: "", depth: depth, kind: .file, size: nil, ignored: false, isExpanded: false,
                isLoading: false, failure: nil, mark: nil, isDeleted: false, isTruncationNote: true
            ))
        }
    }

    /// The truncation note's row id under `dir`: a NUL (never in a workspace path) keeps it apart from every entry.
    nonisolated public static func truncationNotePath(_ dir: String) -> String { "\u{0}truncated/\(dir)" }

    private func failure(of dir: String) -> String? {
        if case .failed(_, let message) = files.listings[dir] { return message }
        return files.refreshFailures[dir]?.message
    }

    public func toggle(_ path: String) async {
        if expanded.remove(path) != nil {
            persist()
            return
        }
        expanded.insert(path)
        persist()
        await reveal(path)
    }

    /// Lists a folder whose listing (first or newest re-list) failed again.
    public func retry(_ path: String) async { await files.load(path) }

    /// Loads `dir`, then each expanded child folder it lists (recursively); expanded children its listing no longer
    /// has are dropped. A folder whose listing failed keeps its expanded children (nothing is known).
    private func reveal(_ dir: String) async {
        let current = run
        await files.load(dir)
        guard current == run else { return }
        await revealChildren(of: dir)
    }

    /// `reveal` for each expanded child of an already listed `dir` (never `dir` itself: a change re-listing a failed
    /// folder must not list it again, and again).
    private func revealChildren(of dir: String) async {
        let current = run
        guard dir.isEmpty || expanded.contains(dir), case .loaded(let entries) = files.listings[dir] else { return }
        let folders = Set(entries.filter { $0.kind == .dir }.map(\.name))
        let children = expanded.filter { !$0.isEmpty && FilesSession.parent(of: $0) == dir }
        let gone = children.filter { !folders.contains(FilesSession.name(of: $0)) }
        if !gone.isEmpty {
            expanded.subtract(gone)
            persist()
        }
        for child in children.subtracting(gone).sorted() {
            await reveal(child)
            guard current == run else { return }
        }
    }

    /// The folder and every ancestor is expanded (the root always is).
    private func isShown(_ dir: String) -> Bool {
        var path = dir
        while !path.isEmpty {
            guard expanded.contains(path) else { return false }
            path = FilesSession.parent(of: path)
        }
        return true
    }

    // MARK: Selection

    public func select(_ path: String?) async {
        // A truncation note is no entry, and a folder is never selected (it only expands): selecting either changes nothing.
        if let path, path.hasPrefix("\u{0}") || entry(path)?.kind == .dir { return }
        selection = path
        persist()
        await loadPreview(quietly: false)
    }

    /// `select` for a view (a List selection, an arrow key): selection, persisted state and a `.loading` preview change
    /// before this returns; the read follows.
    public func choose(_ path: String?) {
        Task.immediate { [weak self] in await self?.select(path) }
    }

    /// `selectResult` for a view: the ancestors expand and the result is selected before this returns.
    public func chooseResult(_ path: String) {
        Task.immediate { [weak self] in await self?.selectResult(path) }
    }

    /// Reads the selected file again (the preview's Retry), showing `.loading` meanwhile.
    public func retryPreview() {
        Task.immediate { [weak self] in await self?.loadPreview(quietly: false) }
    }

    /// `toggle` for a view: the expansion changes before this returns; the folder's listing follows.
    public func toggleNow(_ path: String) {
        Task.immediate { [weak self] in await self?.toggle(path) }
    }

    /// A filter result: its folders expand (so clearing the filter shows it), load, and it is selected and previewed.
    public func selectResult(_ path: String) async {
        var parent = FilesSession.parent(of: path)
        while !parent.isEmpty {
            expanded.insert(parent)
            parent = FilesSession.parent(of: parent)
        }
        selection = path
        persist()
        let current = run
        await reveal("")
        guard current == run, selection == path else { return }
        await loadPreview(quietly: false)
    }

    /// `quietly`: the shown content stays until the new answer arrives, and a lost connection keeps it.
    private func loadPreview(quietly: Bool) async {
        readID += 1
        let id = readID
        let current = run
        guard let path = selection else {
            preview = .none
            return
        }
        if let entry = entry(path) {
            if entry.kind == .dir {
                // A restored (or since replaced) folder: folders are never selected.
                selection = nil
                persist()
                preview = .none
                return
            }
        } else if case .loaded = files.listings[FilesSession.parent(of: path)] {
            // Its folder is loaded and doesn't list it: gone, no read needed.
            preview = gonePreview(path)
            return
        }
        if !quietly { preview = .loading(path: path) }
        readAwaitsConnection = false
        let answer: Result<FileContent, any Error>
        do {
            answer = .success(try await files.read(path))
        } catch is CancellationError {
            return
        } catch {
            answer = .failure(error)
        }
        // An older read of the same path may still fill a preview that is only loading: the newer read (a quiet
        // re-read after a change) replaces it when it answers.
        guard id == readID || (current == run && selection == path && preview == .loading(path: path)) else { return }
        switch answer {
        case .success(let content):
            preview = .content(path: path, content)
        case .failure(let error as ProtocolError) where error.code == .notFound && entry(path)?.kind == .symlink:
            preview = .brokenLink(path: path)
        case .failure(let error as ProtocolError) where error.code == .notFound:
            preview = gonePreview(path)
        case .failure(let error as ProtocolError):
            preview = .failed(path: path, code: error.code, message: error.message)
        case .failure(is ClientError):
            // Not connected (yet, or any more): no failure to show. What shows stays (`.loading` included) and the
            // next listing (the resubscribe re-lists the root) reads again.
            readAwaitsConnection = true
        case .failure:
            preview = .failed(path: path, code: nil, message: Self.unreadable)
        }
    }

    static let unreadable = "Percolator couldn't read this file."
    static let searchFailed = "Percolator couldn't search the session's folder."

    private func gonePreview(_ path: String) -> Preview { marks[path] == .deleted ? .deleted(path: path) : .removed(path: path) }

    private func entry(_ path: String) -> FileEntry? {
        guard case .loaded(let entries) = files.listings[FilesSession.parent(of: path)] else { return nil }
        let name = FilesSession.name(of: path)
        return entries.first { $0.name == name }
    }

    private func handle(_ change: FilesSession.Change) {
        let kept = expanded.filter { path in !change.vanished.contains { Self.isSelfOrDescendant(path, of: $0) } }
        if kept != expanded {
            expanded = kept
            persist()
        }
        // A folder shown again (or for the first time) may list expanded children not loaded yet.
        for dir in change.relisted where isShown(dir) { spawn { await $0.revealChildren(of: dir) } }
        if searchAwaitsConnection, !change.relisted.isEmpty { scheduleSearch() }
        guard let path = selection else { return }
        if change.vanished.contains(where: { Self.isSelfOrDescendant(path, of: $0) }) {
            // Nothing shown (a restored folder not yet listed), nothing to say gone.
            guard preview != .none else { return }
            readID += 1
            readAwaitsConnection = false
            preview = gonePreview(path)
            return
        }
        guard change.relisted.contains(FilesSession.parent(of: path)) || (readAwaitsConnection && !change.relisted.isEmpty) else { return }
        spawn { await $0.loadPreview(quietly: true) }
    }

    /// Never cancelled (`run` and `readID` make a stale one a no-op): a load it started may be shared with another window.
    private func spawn(_ work: @escaping @MainActor (FileTreeModel) async -> Void) {
        Task { [weak self] in
            guard let self else { return }
            await work(self)
        }
    }

    /// The session going `.unavailable` drops its listings (no `Change` says so): the preview and results go with them.
    /// Expansion and selection stay (the window's state, for when the session shows again).
    private func followPhase(_ current: Int) {
        withObservationTracking {
            _ = files.phase
        } onChange: { [weak self] in
            // Called before the change lands: look once it has.
            Task { @MainActor [weak self] in
                guard let self, current == self.run else { return }
                if case .unavailable = self.files.phase {
                    self.readID += 1
                    self.readAwaitsConnection = false
                    self.preview = .none
                    self.searchTask?.cancel()
                    self.searchTask = nil
                    self.searchAwaitsConnection = false
                    self.isSearching = false
                    self.results = nil
                    self.searchError = nil
                }
                self.followPhase(current)
            }
        }
    }

    // MARK: Marks

    /// The session's diff summary; nil (no diff, e.g. not a git repository) clears every mark.
    public func apply(diff summary: DiffSummary?) {
        var next: [String: Mark] = [:]
        for file in summary?.files ?? [] {
            switch file.status {
            case .added: next[file.path] = .added
            case .modified: next[file.path] = .modified
            case .deleted: next[file.path] = .deleted
            case .renamed: next[file.path] = .renamed
            case .untracked: next[file.path] = .untracked
            }
        }
        guard next != marks else { return }
        marks = next
        var deleted: [String: [String]] = [:]
        for (path, mark) in next where mark == .deleted { deleted[FilesSession.parent(of: path), default: []].append(path) }
        deletedByParent = deleted.mapValues { $0.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
        // A gone selection reads as deleted exactly while the diff says so.
        switch preview {
        case .removed(let path), .deleted(let path): preview = gonePreview(path)
        default: break
        }
    }

    /// The session's `DiffSession`: no marks while its diff is unavailable (not a git repository).
    public func apply(diff session: DiffSession) {
        if case .unavailable = session.phase {
            apply(diff: nil)
        } else {
            apply(diff: session.summary)
        }
    }

    /// The path has changes in the session's diff (Open in Diff applies).
    public func isChanged(_ path: String) -> Bool { marks[path] != nil }

    // MARK: Filter

    private func scheduleSearch() {
        searchTask?.cancel()
        searchTask = nil
        searchAwaitsConnection = false
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        // Blank, or stopped (`start` searches for the filter then): nothing from an earlier query stays.
        guard !query.isEmpty, token != nil else {
            results = nil
            searchError = nil
            isSearching = false
            return
        }
        isSearching = true
        let delay = debounce
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            let answer: Result<FileSearchResult, any Error>
            do {
                answer = .success(try await self.files.search(query))
            } catch {
                answer = .failure(error)
            }
            guard !Task.isCancelled, self.filter.trimmingCharacters(in: .whitespacesAndNewlines) == query else { return }
            switch answer {
            case .success(let found):
                self.isSearching = false
                self.results = found
                self.searchError = nil
            case .failure(is ClientError):
                // Not connected: still searching; the next listing (the resubscribe) asks again.
                self.searchAwaitsConnection = true
            case .failure(let error):
                self.isSearching = false
                self.searchError = (error as? ProtocolError)?.message ?? Self.searchFailed
            }
        }
    }

    private func persist() {
        let state = FilesViewState(expanded: expanded, selected: selection)
        guard state != persisted else { return }
        persisted = state
        onStateChange(state)
    }

    private static func join(_ dir: String, _ name: String) -> String { dir.isEmpty ? name : "\(dir)/\(name)" }

    private static func isSelfOrDescendant(_ path: String, of dir: String) -> Bool { path == dir || path.hasPrefix(dir + "/") }
}
