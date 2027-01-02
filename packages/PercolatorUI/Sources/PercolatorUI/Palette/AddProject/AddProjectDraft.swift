import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// Add Project's palette step (#916, was the sheet of #208): the host's folders through `HostBrowserModel`, what ↵ adds
/// (a folder that is already a project is shown instead), and the refusal of the last add. The page's view draws it.
@MainActor @Observable
public final class AddProjectDraft {
    public enum Tab: String, CaseIterable, Sendable {
        case folder, clone, new

        var title: String {
            switch self {
            case .folder: paletteText("Folder")
            case .clone: paletteText("Clone")
            case .new: paletteText("New")
            }
        }
    }

    public var tab: Tab
    /// The Clone tab (#1726); nil on a daemon that can't clone.
    public let clone: CloneDraft?
    /// The New tab (#368); nil on a daemon that can't create projects.
    public let create: NewProjectDraft?
    public let browser: HostBrowserModel
    /// The repositories in the folder picked (#1727); nil on a daemon that can't list them.
    public let offer: RepositoryOffer?
    /// The repositories already used with an agent (#1728); nil on a daemon that can't list them.
    public let suggestions: SuggestedRepositories?
    /// The space it lands in (#1725).
    public let placement: ProjectPlacement
    /// The host's name (the breadcrumb's home) and whether it is This Mac (its privacy pane can be opened).
    public let hostName: String
    public let isLocal: Bool
    public private(set) var isAdding = false
    /// The project added, or the existing one the person asked to see; the host then closes the palette.
    @ObservationIgnored public var onAdded: (@MainActor (Project) -> Void)?
    /// The step still shows: a folder whose lookup the person didn't wait for isn't added.
    @ObservationIgnored var isShown: @MainActor () -> Bool = { true }
    /// What several are added from: still there, the first is shown.
    public enum SeveralSource: Equatable, Sendable {
        /// The repositories in a folder (#1727).
        case folder(String)
        /// The ones used with an agent (#1728).
        case suggestions
    }

    /// Several were added to the space, or some refused, from the source given.
    @ObservationIgnored public var onAddedSeveral: (@MainActor (AddedProjects, SpaceID?, SeveralSource) -> Void)?

    @ObservationIgnored private let requestSeveral: @MainActor @Sendable ([String], SpaceID?) async -> AddedProjects
    @ObservationIgnored private let request: @MainActor @Sendable (String, SpaceID?) async throws -> Project
    @ObservationIgnored private let existing: @MainActor (ProjectID) -> Project?
    @ObservationIgnored private var started = false
    /// A refusal belongs to the folder it was for: it goes away once another target shows.
    private var failure: (target: HostBrowserModel.Target, text: String)?

    public init(
        hostName: String, isLocal: Bool, placement: ProjectPlacement, browse: @escaping @MainActor @Sendable (String?, SpaceID?) async throws -> HostDirectory,
        add: @escaping @MainActor @Sendable (String, SpaceID?) async throws -> Project, existing: @escaping @MainActor (ProjectID) -> Project?,
        clone: CloneDraft? = nil, create: NewProjectDraft? = nil, offer: RepositoryOffer? = nil, suggestions: SuggestedRepositories? = nil,
        addSeveral: @escaping @MainActor @Sendable ([String], SpaceID?) async -> AddedProjects = { _, _ in AddedProjects() }
    ) {
        self.offer = offer
        self.suggestions = suggestions
        requestSeveral = addSeveral
        self.clone = clone
        self.create = create
        // Filled in from a link or a panel: that is what it was opened for.
        tab = clone?.address.isEmpty == false ? .clone : .folder
        // Without a path the daemon opens where the chosen space's projects are.
        browser = HostBrowserModel(selectsEntry: true) { path in try await browse(path, path == nil ? placement.space : nil) }
        self.placement = placement
        self.hostName = hostName
        self.isLocal = isLocal
        self.request = add
        self.existing = existing
        browser.onChange = { [weak browser, weak offer] in offer?.follow(browser?.plainFolder, opened: browser?.directory?.path) }
    }

    /// Loads the daemon's starting folder, once (the view appearing again keeps the folder shown).
    public func start() async {
        guard !started else { return }
        started = true
        // Its own task: a push that makes the view disappear for a moment cancels the view's, and nothing would load again.
        let browser = browser
        if let suggestions { Task { await suggestions.load() } }
        await Task { await browser.start() }.value
    }

    /// The person picked another space: the browser opens at its folder, unless they already went somewhere or haven't
    /// seen it yet. Repositories they picked from count as well.
    public func choose(space: SpaceID) async {
        guard !isAdding, await placement.choose(space: space), started, offer?.isTouched != true else { return }
        await browser.restart()
    }

    /// ↵'s title on the shown tab, for the palette's footer; nil where ↵ does nothing.
    public var primaryTitle: String? {
        switch tab {
        case .folder: return showsSuggestions || offersRepositories ? (canAdd ? addTitle : nil) : paletteText("Add")
        case .new: return create?.isCreating == true ? nil : paletteText("Create")
        case .clone:
            return switch clone?.screen {
            case .form, nil: paletteText("Clone")
            case .running: nil
            case .failed: paletteText("Try Again")
            }
        }
    }

    /// The ways in the host's daemon has.
    var tabs: [Tab] { Tab.allCases.filter { $0 == .folder || ($0 == .clone && clone != nil) || ($0 == .new && create != nil) } }

    /// The folder browser shows, so its keys do something.
    public var browsesFolders: Bool { shownBrowser != nil }

    /// The folder browser takes the palette's arrows while it shows.
    var shownBrowser: HostBrowserModel? { tab == .folder && !showsSuggestions ? browser : nil }

    /// The repositories used with an agent show in place of the folders (#1728).
    public var showsSuggestions: Bool { tab == .folder && suggestions?.isShown == true }

    /// What to warn about in what Add adds: the picked folder, or the first selected suggestion with a risk.
    var risk: FolderRisk? { showsSuggestions ? suggestions?.risk : browser.risk }

    public var error: String? {
        if showsSuggestions { return suggestions?.failure }
        guard let failure, failure.target == browser.target else { return nil }
        return failure.text
    }

    public var canAdd: Bool {
        guard !isAdding else { return false }
        if showsSuggestions, let suggestions { return !suggestions.isLooking && !suggestions.selected.isEmpty }
        return browser.canAdd && (!offersRepositories || offer?.selected.isEmpty == false)
    }

    /// The folder picked holds repositories: Add adds the selected ones.
    public var offersRepositories: Bool { offer?.names.isEmpty == false && offer?.folder == browser.plainFolder }

    public var addTitle: String {
        if showsSuggestions {
            let count = suggestions?.selected.count ?? 0
            return count == 0 ? paletteText("Add") : RepositoryOfferText.add(count: count)
        }
        if let offer, offersRepositories { return RepositoryOfferText.add(count: offer.selected.count) }
        return if case .add(_, let name) = browser.target { paletteText("Add “\(name)”") } else { paletteText("Add") }
    }

    /// ↵: adds the target, or shows it when it already is a project. False: nothing to do (or an add is under way).
    @discardableResult public func commit() async -> Bool {
        if tab == .clone, let clone { return await clone.commit() }
        if tab == .new, let create { return await create.commit() }
        if showsSuggestions { return await addSuggested() }
        switch browser.target {
        case .existing(let id, _):
            return show(id)
        case .add(let path, _):
            if offersRepositories { return await addSelected(in: path) }
            if await findsRepositories(in: path) { return false }
            return await add(path: path)
        case .none:
            return false
        }
    }

    /// Shows the existing project `id`; false when the store no longer lists it.
    @discardableResult public func show(_ id: ProjectID) -> Bool {
        guard !isAdding, let project = existing(id) else { return false }
        onAdded?(project)
        return true
    }

    /// The folder itself, whatever it holds.
    @discardableResult public func addFolder() async -> Bool {
        guard let path = browser.plainFolder else { return false }
        return await add(path: path)
    }

    /// Looks before a folder is added that the daemon hasn't looked into yet. True: repositories are on offer now, or the
    /// person went to another folder, tab or out of the palette meanwhile; nothing is added.
    private func findsRepositories(in path: String) async -> Bool {
        guard canAdd, let offer, offer.folder == path, !offer.isSettled else { return false }
        isAdding = true
        defer { isAdding = false }
        await offer.confirm()
        return offersRepositories || browser.plainFolder != path || tab != .folder || showsSuggestions || !isShown()
    }

    private func addSuggested() async -> Bool {
        guard canAdd, let suggestions else { return false }
        let space = placement.space, paths = suggestions.selected.map(\.path)
        isAdding = true
        defer { isAdding = false }
        let added = await requestSeveral(paths, space)
        suggestions.added(paths: Set(paths).subtracting(added.failures.map(\.path)), failure: RepositoryOfferText.failure(added))
        onAddedSeveral?(added, space, .suggestions)
        return added.failures.isEmpty
    }

    private func addSelected(in folder: String) async -> Bool {
        guard canAdd, let offer else { return false }
        let target = browser.target, space = placement.space
        isAdding = true
        defer { isAdding = false }
        let paths = offer.selectedPaths
        let added = await requestSeveral(paths, space)
        if offer.folder == folder { offer.remove(paths: Set(paths).subtracting(added.failures.map(\.path))) }
        failure = RepositoryOfferText.failure(added).map { (target, $0) }
        onAddedSeveral?(added, space, .folder(folder))
        return added.failures.isEmpty
    }

    /// The person still looks at what the add started from.
    func shows(_ source: SeveralSource) -> Bool {
        switch source {
        case .folder(let folder): shownBrowser != nil && browser.plainFolder == folder
        case .suggestions: showsSuggestions
        }
    }

    private func add(path: String) async -> Bool {
        guard browser.canAdd, !isAdding else { return false }
        let target = browser.target
        isAdding = true
        defer { isAdding = false }
        do {
            let project = try await request(path, placement.space)
            failure = nil
            onAdded?(project)
            return true
        } catch {
            failure = (target, ErrorMessage.text(for: error))
            return false
        }
    }
}

/// Add Project's palette page.
public enum AddProjectPage {
    @MainActor public static func make(_ draft: AddProjectDraft) -> PalettePage {
        PalettePage(id: "add-project", title: paletteText("Add Project"), content: .addProject(draft))
    }
}

extension AddProjectDraft {
    /// On `store`'s host, as both apps open it. `address`: what Clone is filled in with (a link or a panel whose remote no
    /// project holds). `isShown`: a palette still shows this draft. `added` is given the space it went in. A clone or creation
    /// that ends once the person went on to something else, in the palette or out of it, is only listed (`addedUnseen`) or
    /// reported (`failedUnseen`).
    public convenience init(
        store: DaemonStore, hostName: String, isLocal: Bool, placement: ProjectPlacement, address: String? = nil,
        isShown: @escaping @MainActor (AddProjectDraft) -> Bool, added: @escaping @MainActor (Project, SpaceID?) -> Void,
        addedUnseen: @escaping @MainActor (Project, SpaceID?) -> Void, failedUnseen: @escaping @MainActor (String) -> Void
    ) {
        let clone = store.supportsClone
            ? CloneDraft(address: address ?? "", hostName: hostName, isLocal: isLocal, placement: placement, source: CloneDraft.Source(store: store))
            : nil
        let create = store.supportsCreate
            ? NewProjectDraft(hostName: hostName, isLocal: isLocal, placement: placement, source: NewProjectDraft.Source(store: store)) : nil
        self.init(
            hostName: hostName, isLocal: isLocal, placement: placement, browse: { path, space in try await store.browseHost(path: path, space: space) },
            add: { path, space in try await store.addProject(path: path, space: space) }, existing: { id in store.projects.first { $0.id == id } },
            clone: clone, create: create,
            offer: store.supportsRepositories ? RepositoryOffer { try await store.repositories(in: $0, opened: $1) } : nil,
            suggestions: store.supportsUsedRepositories
                ? SuggestedRepositories(
                    providerName: { ProviderDisplay.name(for: store.providerInfo(for: $0)) }, find: { try await store.usedRepositories(includesGuarded: $0) })
                : nil,
            addSeveral: { await store.addProjects(paths: $0, space: $1) })
        onAdded = { added($0, placement.space) }
        self.isShown = { [weak self] in self.map(isShown) ?? false }
        onAddedSeveral = { [weak self] outcome, space, source in
            let isWatched = self.map { isShown($0) && $0.shows(source) } ?? false
            var projects = outcome.projects
            // The first is selected, once all are added: with some refused the palette stays, for the rest.
            let shown = isWatched && outcome.failures.isEmpty && !projects.isEmpty ? projects.removeFirst() : nil
            // Last one first: each joins a group at its end as it is now, so before the ones sent ahead of it.
            for project in projects.reversed() { addedUnseen(project, space) }
            if let shown { added(shown, space) }
            if !isWatched, let text = RepositoryOfferText.failure(outcome) { failedUnseen(text) }
        }
        // The clone keeps its form until it ends; the palette keeps only the draft around it.
        let shows: @MainActor (ProjectClone) -> Bool = { [weak self] ended in
            guard let self else { return false }
            return isShown(self) && tab == .clone && self.clone?.shows(ended) == true
        }
        clone?.onCloned = { project, ended in shows(ended) ? added(project, ended.space) : addedUnseen(project, ended.space) }
        clone?.onFailed = { failure, ended in if !shows(ended) { failedUnseen(failure.summary) } }
        let showsCreate: @MainActor () -> Bool = { [weak self] in
            guard let self else { return false }
            return isShown(self) && tab == .new
        }
        create?.onCreated = { project, space in showsCreate() ? added(project, space) : addedUnseen(project, space) }
        create?.onFailed = { failure in if !showsCreate() { failedUnseen(failure.summary) } }
    }
}
