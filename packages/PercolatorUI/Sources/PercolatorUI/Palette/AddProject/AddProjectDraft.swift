import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// Add Project's palette step (#916, was the sheet of #208): the host's folders through `HostBrowserModel`, what ↵ adds
/// (a folder that is already a project is shown instead), and the refusal of the last add. The page's view draws it.
@MainActor @Observable
public final class AddProjectDraft {
    public let browser: HostBrowserModel
    /// The host's name (the breadcrumb's home) and whether it is This Mac (its privacy pane can be opened).
    public let hostName: String
    public let isLocal: Bool
    public private(set) var isAdding = false
    /// The project added, or the existing one the person asked to see; the host then closes the palette.
    @ObservationIgnored public var onAdded: (@MainActor (Project) -> Void)?

    @ObservationIgnored private let request: @MainActor @Sendable (String) async throws -> Project
    @ObservationIgnored private let existing: @MainActor (ProjectID) -> Project?
    @ObservationIgnored private var started = false
    /// A refusal belongs to the folder it was for: it goes away once another target shows.
    private var failure: (target: HostBrowserModel.Target, text: String)?

    public init(
        hostName: String, isLocal: Bool, browse: @escaping HostBrowserModel.Browse,
        add: @escaping @MainActor @Sendable (String) async throws -> Project, existing: @escaping @MainActor (ProjectID) -> Project?
    ) {
        browser = HostBrowserModel(selectsEntry: true, browse: browse)
        self.hostName = hostName
        self.isLocal = isLocal
        self.request = add
        self.existing = existing
    }

    /// Loads the daemon's starting folder, once (the view appearing again keeps the folder shown).
    public func start() async {
        guard !started else { return }
        started = true
        await browser.start()
    }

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
            let project = try await request(path)
            failure = nil
            onAdded?(project)
            return true
        } catch {
            failure = (target, ErrorMessage.text(for: error))
            return false
        }
    }

    // MARK: Navigation

    public func moveSelection(by delta: Int) { browser.moveSelection(by: delta) }

    /// ⌘↓: opens the selected folder (not an unreadable one).
    public func openSelected() async {
        guard let name = browser.selection, let directory = browser.directory,
              let entry = directory.entries.first(where: { $0.name == name }) else { return }
        await browser.open(entry: entry, in: directory.path)
    }

    /// ⌘↑: the enclosing folder.
    public func openEnclosing() async {
        guard let parent = browser.directory?.parent else { return }
        await browser.open(parent)
    }

    public func goBack() async { await browser.goBack() }
    public func goForward() async { await browser.goForward() }
}

/// Add Project's palette page.
public enum AddProjectPage {
    @MainActor public static func make(_ draft: AddProjectDraft) -> PalettePage {
        PalettePage(id: "add-project", title: paletteText("Add Project"), content: .addProject(draft))
    }
}
