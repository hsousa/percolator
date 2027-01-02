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
    /// The space it lands in (#1725).
    public let placement: ProjectPlacement
    /// The host's name (the breadcrumb's home) and whether it is This Mac (its privacy pane can be opened).
    public let hostName: String
    public let isLocal: Bool
    public private(set) var isAdding = false
    /// The project added, or the existing one the person asked to see; the host then closes the palette.
    @ObservationIgnored public var onAdded: (@MainActor (Project) -> Void)?

    @ObservationIgnored private let request: @MainActor @Sendable (String, SpaceID?) async throws -> Project
    @ObservationIgnored private let existing: @MainActor (ProjectID) -> Project?
    @ObservationIgnored private var started = false
    /// A refusal belongs to the folder it was for: it goes away once another target shows.
    private var failure: (target: HostBrowserModel.Target, text: String)?

    public init(
        hostName: String, isLocal: Bool, placement: ProjectPlacement, browse: @escaping @MainActor @Sendable (String?, SpaceID?) async throws -> HostDirectory,
        add: @escaping @MainActor @Sendable (String, SpaceID?) async throws -> Project, existing: @escaping @MainActor (ProjectID) -> Project?,
        clone: CloneDraft? = nil, create: NewProjectDraft? = nil
    ) {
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
    }

    /// Loads the daemon's starting folder, once (the view appearing again keeps the folder shown).
    public func start() async {
        guard !started else { return }
        started = true
        // Its own task: a push that makes the view disappear for a moment cancels the view's, and nothing would load again.
        let browser = browser
        await Task { await browser.start() }.value
    }

    /// The person picked another space: the browser opens at its folder, unless they already went somewhere or haven't
    /// seen it yet.
    public func choose(space: SpaceID) async {
        guard !isAdding, await placement.choose(space: space), started else { return }
        await browser.restart()
    }

    /// ↵'s title on the shown tab, for the palette's footer; nil where ↵ does nothing.
    public var primaryTitle: String? {
        switch tab {
        case .folder: return paletteText("Add")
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
    var shownBrowser: HostBrowserModel? { tab == .folder ? browser : nil }

    public var error: String? {
        guard let failure, failure.target == browser.target else { return nil }
        return failure.text
    }

    public var canAdd: Bool { browser.canAdd && !isAdding }

    public var addTitle: String {
        if case .add(_, let name) = browser.target { paletteText("Add “\(name)”") } else { paletteText("Add") }
    }

    /// ↵: adds the target, or shows it when it already is a project. False: nothing to do (or an add is under way).
    @discardableResult public func commit() async -> Bool {
        if tab == .clone, let clone { return await clone.commit() }
        if tab == .new, let create { return await create.commit() }
        switch browser.target {
        case .existing(let id, _):
            return show(id)
        case .add(let path, _):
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

    private func add(path: String) async -> Bool {
        guard canAdd else { return false }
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
            clone: clone, create: create)
        onAdded = { added($0, placement.space) }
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
