import Foundation
import Observation
import PercolatorProtocol

/// Add Project's browser state (#208): the folder shown, back/forward history, selection, and what Add would add.
@MainActor @Observable
public final class HostBrowserModel {
    public typealias Browse = @Sendable (String?) async throws -> HostDirectory

    public enum Target: Equatable, Sendable {
        case none
        case add(path: String, name: String)
        case existing(ProjectID, name: String)
    }

    public struct Crumb: Equatable, Sendable {
        /// Nil: the host's home (the view shows the host's name).
        public var name: String?
        public var path: String

        public init(name: String?, path: String) {
            self.name = name
            self.path = path
        }
    }

    public private(set) var directory: HostDirectory?
    public private(set) var isLoading = false
    public private(set) var error: (any Error)?
    /// The selected entry's name.
    public var selection: String? {
        didSet {
            // Picking the row that came up selected is a choice too.
            personSelected = !isShowingLoad
            if selection != oldValue { onChange?() }
        }
    }
    /// Another folder shows, or another entry is selected (the location picker's, #1725).
    @ObservationIgnored public var onChange: (() -> Void)?

    private let browse: Browse
    private var back: [String] = []
    private var forward: [String] = []
    /// The path the last load asked for (nil = the daemon's starting folder), for Retry.
    private var requested: String?
    /// The history step the last load carried, so Retry commits it on success.
    private var requestedStep = HistoryStep.none
    private(set) var loadID = 0
    @ObservationIgnored private var personSelected = false
    @ObservationIgnored private var isShowingLoad = false

    /// `selectsEntry`: every loaded folder focuses a row, like a list that always has a current row (Add Project's
    /// palette step, #916): the folder just left when going up, else the first entry. Off: nothing is selected.
    private let selectsEntry: Bool

    public init(selectsEntry: Bool = false, browse: @escaping Browse) {
        self.selectsEntry = selectsEntry
        self.browse = browse
    }

    public var canGoBack: Bool { !back.isEmpty }
    public var canGoForward: Bool { !forward.isEmpty }

    /// Loads `path`, or the daemon's starting folder.
    public func start(at path: String? = nil) async {
        await load(path)
    }

    /// The person opened a folder or selected one, rather than what came up by itself.
    public var personMoved: Bool {
        canGoBack || canGoForward || requestedStep != .none || personSelected
    }

    /// Opens the daemon's starting folder again, as the chosen space moved it (#1725); not once the person moved.
    public func restart() async {
        guard !personMoved else { return }
        await load(nil)
    }

    public func open(_ path: String) async {
        if path == directory?.path {
            // Already shown: only dismisses an error left by a failed load of another path.
            if error != nil {
                error = nil
                requested = path
                requestedStep = .none
            }
            return
        }
        // Already on its way (a repeated click): one load, one history step.
        if isLoading, requested == path, requestedStep == .open { return }
        await load(path, history: .open)
    }

    /// Opens `entry` of the listing of `folder` (the folder shown when the person acted). Ignored once another folder
    /// shows: a repeated click (chevron + double-click) landing after the first open must not descend again.
    public func open(entry: HostEntry, in folder: String) async {
        guard !entry.unreadable, directory?.path == folder else { return }
        await open(Self.join(folder, entry.name))
    }

    /// ↑/↓: the entry `delta` rows from the selected one, clamped to the listing (none selected: the first for ↓, the last
    /// for ↑). An empty folder keeps no selection.
    public func moveSelection(by delta: Int) {
        guard let entries = directory?.entries, !entries.isEmpty else { return }
        guard let current = selection.flatMap({ name in entries.firstIndex { $0.name == name } }) else {
            selection = (delta < 0 ? entries.last : entries.first)?.name
            return
        }
        selection = entries[min(max(current + delta, 0), entries.count - 1)].name
    }

    public func goBack() async {
        guard let previous = back.last else { return }
        await load(previous, history: .back)
    }

    public func goForward() async {
        guard let next = forward.last else { return }
        await load(next, history: .forward)
    }

    /// Retries the failed load with its history step; nothing to retry while no error shows.
    public func retry() async {
        guard error != nil else { return }
        await load(requested, history: requestedStep)
    }

    /// The folder a new one would go in (#1725): the selected entry, else the folder shown. Nil before anything loaded, and
    /// for an entry that can't be read.
    public var parentFolder: String? {
        guard let directory else { return nil }
        guard let entry = selectedEntry else { return directory.path }
        return entry.unreadable ? nil : Self.join(directory.path, entry.name)
    }

    /// Opens the selected folder (not an unreadable one).
    public func openSelected() async {
        guard let directory, let entry = selectedEntry else { return }
        await open(entry: entry, in: directory.path)
    }

    /// Opens the enclosing folder.
    public func openEnclosing() async {
        guard let parent = directory?.parent else { return }
        await open(parent)
    }

    /// What Add adds: the selected entry, else the folder shown. Projects are repo roots (`project.add` maps any path
    /// inside a work tree to its root), so a folder inside a repo targets the repo root instead; a selected entry that is
    /// itself a repo (nested repo, submodule) targets itself.
    public var target: Target { choice.target }

    /// What the daemon warns about for `target` (#544); nil for a folder that already is a project.
    public var risk: FolderRisk? {
        if case .add = target { choice.risk } else { nil }
    }

    private var choice: (target: Target, risk: FolderRisk?) {
        guard let directory else { return (.none, nil) }
        if let entry = selectedEntry {
            if let id = entry.projectID { return (.existing(id, name: entry.name), entry.risk) }
            if entry.unreadable { return (.none, entry.risk) }
            if !entry.isRepo, let repository = directory.repository { return (Self.target(repository), repository.risk) }
            return (.add(path: Self.join(directory.path, entry.name), name: entry.name), entry.risk)
        }
        if let repository = directory.repository { return (Self.target(repository), repository.risk) }
        let name = Self.name(of: directory.path)
        if let id = directory.projectID { return (.existing(id, name: name), directory.risk) }
        return (.add(path: directory.path, name: name), directory.risk)
    }

    /// `target`'s path when that folder isn't in a repository: it may hold some (#1727).
    public var plainFolder: String? {
        guard case .add(let path, _) = target, directory?.repository == nil, selectedEntry?.isRepo != true else { return nil }
        return path
    }

    /// The containing repo's name when `target` is that repo rather than the selected or shown folder itself (the
    /// sheet says so, so "Add “root”" makes sense).
    public var containingRepository: String? {
        guard let directory, let repository = directory.repository else { return nil }
        if let entry = selectedEntry {
            return entry.projectID == nil && !entry.unreadable && !entry.isRepo ? Self.name(of: repository.path) : nil
        }
        return repository.path == directory.path ? nil : Self.name(of: repository.path)
    }

    /// Add is offered: something addable and the listing it came from is current (no error, no load in flight).
    public var canAdd: Bool {
        guard error == nil, !isLoading, case .add = target else { return false }
        return true
    }

    private var selectedEntry: HostEntry? {
        guard let selection else { return nil }
        return directory?.entries.first { $0.name == selection }
    }

    private static func target(_ repository: HostRepository) -> Target {
        let name = name(of: repository.path)
        if let id = repository.projectID { return .existing(id, name: name) }
        return .add(path: repository.path, name: name)
    }

    private static func name(of path: String) -> String {
        path == "/" ? "/" : (path as NSString).lastPathComponent
    }

    public static func crumbs(for path: String, home: String) -> [Crumb] {
        let base: Crumb
        let rest: Substring
        if path == home {
            return [Crumb(name: nil, path: home)]
        } else if path.hasPrefix(home + "/") {
            base = Crumb(name: nil, path: home)
            rest = path.dropFirst(home.count + 1)
        } else {
            base = Crumb(name: "/", path: "/")
            rest = path.dropFirst()
        }
        var crumbs = [base]
        var current = base.path
        for component in rest.split(separator: "/") {
            current = join(current, String(component))
            crumbs.append(Crumb(name: String(component), path: current))
        }
        return crumbs
    }

    public nonisolated static func displayPath(_ path: String, home: String) -> String {
        guard !home.isEmpty else { return path }
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    private static func join(_ folder: String, _ name: String) -> String {
        folder == "/" ? "/" + name : folder + "/" + name
    }

    private static func entryToSelect(in directory: HostDirectory, leaving left: String?) -> String? {
        if let left, left != directory.path, (left as NSString).deletingLastPathComponent == directory.path {
            let name = name(of: left)
            if directory.entries.contains(where: { $0.name == name }) { return name }
        }
        return directory.entries.first?.name
    }

    /// What a successful load does to the history. Applied only when the load succeeds and is still current,
    /// against the folder shown at that moment, so failed or superseded loads never touch it.
    private enum HistoryStep {
        case none, open, back, forward
    }

    private func load(_ path: String?, history: HistoryStep = .none) async {
        loadID += 1
        let id = loadID
        requested = path
        requestedStep = history
        isLoading = true
        error = nil
        do {
            let next = try await browse(path)
            guard id == loadID else { return }
            let shown = directory?.path
            switch history {
            case .none: break
            case .open:
                if let shown { back.append(shown) }
                forward.removeAll()
            case .back:
                back.removeLast()
                if let shown { forward.append(shown) }
            case .forward:
                forward.removeLast()
                if let shown { back.append(shown) }
            }
            directory = next
            isShowingLoad = true
            selection = selectsEntry ? Self.entryToSelect(in: next, leaving: shown) : nil
            isShowingLoad = false
            if next.path != shown { onChange?() }
        } catch {
            guard id == loadID else { return }
            if !(error is CancellationError) { self.error = error }
        }
        isLoading = false
    }
}
