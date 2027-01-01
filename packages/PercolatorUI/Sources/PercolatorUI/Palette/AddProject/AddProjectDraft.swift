import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// Add Project's palette step (#916, was the sheet of #208): the host's folders through `HostBrowserModel`, what ↵ adds
/// (a folder that is already a project is shown instead), and the refusal of the last add. The page's view draws it.
@MainActor @Observable
public final class AddProjectDraft {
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
        add: @escaping @MainActor @Sendable (String, SpaceID?) async throws -> Project, existing: @escaping @MainActor (ProjectID) -> Project?
    ) {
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

    /// The person picked another space: the browser opens at its folder, unless they already went somewhere.
    public func choose(space: SpaceID) async {
        guard !isAdding, await placement.choose(space: space) else { return }
        await browser.restart()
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
