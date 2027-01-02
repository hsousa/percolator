import Foundation
import Observation
import PercolatorProtocol

/// Where a project being added goes (#1725): its space, and for a cloned or new one the folder it is made in. The one home
/// of both rules for Add Project, Clone, New and an agent's request.
///
/// The location is the daemon's default for the space (`host.browse` without a path) until the person chooses one:
/// changing the space moves it until then, never after. An agent may suggest one with its space (#1732): it stands in for that
/// space's default, and is nobody's choice.
@MainActor @Observable
public final class ProjectPlacement {
    /// The daemon's starting folder for a project added to a space.
    public typealias DefaultFolder = @MainActor @Sendable (SpaceID?) async throws -> HostDirectory

    /// The parent folder. Nil until `loadLocation` answered.
    public private(set) var location: String?
    /// The person chose the location, so the space no longer moves it.
    public private(set) var isLocationChosen = false
    /// The host's home, to shorten paths with.
    public private(set) var home: String?
    /// Another default location is on its way: `location` is still the last one.
    public private(set) var isLocating = false
    public private(set) var locationError: (any Error)?

    @ObservationIgnored private let currentSpaces: @MainActor () -> [SidebarSpace]
    @ObservationIgnored private let suggested: @MainActor () -> SpaceID?
    @ObservationIgnored private let defaultFolder: DefaultFolder
    @ObservationIgnored private var suggestedLocation: (space: SpaceID?, path: String)?
    private var picked: SpaceID?
    private var followsSpace = false
    private var loadID = 0

    /// `spaces`: the host's as they are now (none from a daemon without spaces); `suggested`: the space until the person picks
    /// one, asked again each time, so a space deleted meanwhile gives way.
    public init(
        spaces: @escaping @MainActor () -> [SidebarSpace], suggested: @escaping @MainActor () -> SpaceID?,
        suggestedLocation: String? = nil, defaultFolder: @escaping DefaultFolder
    ) {
        self.suggestedLocation = suggestedLocation.map { (suggested(), $0) }
        currentSpaces = spaces
        self.suggested = suggested
        self.defaultFolder = defaultFolder
    }

    // MARK: Space

    /// The spaces to choose between: empty when there is no choice (one space, or a daemon without spaces).
    public var choices: [SidebarSpace] {
        let spaces = currentSpaces()
        return spaces.count > 1 ? spaces : []
    }

    /// The space the project lands in: the picked one while it exists, else the suggested one.
    public var space: SpaceID? {
        if let picked, currentSpaces().contains(where: { $0.id == picked }) { return picked }
        return suggested()
    }

    /// The person picked `id`; an unknown space is ignored. A location that follows the space moves with it. True: another
    /// space than before.
    @discardableResult public func choose(space id: SpaceID) async -> Bool {
        guard currentSpaces().contains(where: { $0.id == id }) else { return false }
        let before = space
        picked = id
        guard id != before else { return false }
        if followsSpace, !isLocationChosen { await load() }
        return true
    }

    // MARK: Location

    /// Asks for the default location, once; from then on it follows the space. Again after a failure.
    public func loadLocation() async {
        guard !isLocationChosen, !followsSpace || locationError != nil else { return }
        followsSpace = true
        await load()
    }

    /// The person chose `path` (the location picker's answer): it stays, whatever the space.
    public func choose(location path: String) {
        loadID += 1
        location = path
        isLocationChosen = true
        locationError = nil
        isLocating = false
    }

    /// Another device settled on `space` and `path` (nil: no location) for the same project: taken over while nothing was
    /// chosen here.
    public func adopt(space: SpaceID?, location path: String?) {
        guard !isLocationChosen, picked == nil || picked == space else { return }
        if let space, currentSpaces().contains(where: { $0.id == space }) { picked = space }
        guard let path else { return }
        suggestedLocation = (self.space, path)
        guard followsSpace else { return }
        loadID += 1
        (location, locationError, isLocating) = (path, nil, false)
    }

    private func load() async {
        loadID += 1
        let id = loadID
        locationError = nil
        if let suggestedLocation, suggestedLocation.space == space {
            location = suggestedLocation.path
            isLocating = false
            return
        }
        isLocating = true
        defer { if id == loadID { isLocating = false } }
        do {
            let directory = try await defaultFolder(space)
            // A later space, or the person's own choice, came first.
            guard id == loadID else { return }
            location = directory.path
            home = directory.home
        } catch {
            guard id == loadID else { return }
            locationError = error
        }
    }
}

extension ProjectPlacement {
    /// On `store`'s host: its spaces as the sidebar has them, and the daemon's default folder.
    public convenience init(store: DaemonStore, suggested: @escaping @MainActor () -> SpaceID?, suggestedLocation: String? = nil) {
        self.init(
            spaces: { store.supportsSpaces ? store.sidebar.spaces : [] }, suggested: suggested, suggestedLocation: suggestedLocation,
            defaultFolder: { try await store.browseHost(path: nil, space: $0) })
    }
}
