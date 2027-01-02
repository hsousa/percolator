import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// Add Project's Clone tab (#1726): a repository's address, where its project goes (`ProjectPlacement`, shared with the other
/// tabs), and the clone once it runs. The daemon clones; closing the form changes nothing.
@MainActor @Observable
public final class CloneDraft {
    /// What the host does for it: a `DaemonStore`'s (`init(store:)`), or a test's.
    public struct Source {
        public var clones: @MainActor () -> [ProjectClone]
        public var start: @MainActor (_ url: String, _ parent: String, SpaceID?) async throws -> ProjectClone
        public var cancel: @MainActor (String) async throws -> Void
        public var follow: @MainActor (String, @escaping @MainActor (ProjectClone?) -> Void) -> Void
        public var project: @MainActor (ProjectID) -> Project?
        public var browse: HostBrowserModel.Browse
        public var check: LocationPickerModel.Check

        public init(
            clones: @escaping @MainActor () -> [ProjectClone], start: @escaping @MainActor (String, String, SpaceID?) async throws -> ProjectClone,
            cancel: @escaping @MainActor (String) async throws -> Void,
            follow: @escaping @MainActor (String, @escaping @MainActor (ProjectClone?) -> Void) -> Void,
            project: @escaping @MainActor (ProjectID) -> Project?, browse: @escaping HostBrowserModel.Browse, check: @escaping LocationPickerModel.Check
        ) {
            self.clones = clones
            self.start = start
            self.cancel = cancel
            self.follow = follow
            self.project = project
            self.browse = browse
            self.check = check
        }

        public init(store: DaemonStore) {
            self.init(
                clones: { store.projectClones }, start: { try await store.cloneProject(url: $0, parent: $1, space: $2) },
                cancel: { try await store.cancelClone($0) }, follow: { store.followClone($0, ended: $1) },
                project: { id in store.projects.first { $0.id == id } }, browse: { try await store.browseHost(path: $0) },
                check: { try await store.checkDestination(parent: $0, name: $1, opened: $2) })
        }
    }

    /// What the tab shows.
    public enum Screen: Equatable {
        case form
        case running(ProjectClone)
        case failed(ProjectClone)
    }

    public var address: String {
        didSet {
            guard address != oldValue else { return }
            refusal = nil
            destination.update(name: repositoryName)
        }
    }
    public let placement: ProjectPlacement
    /// Whether the project can go where it would.
    public let destination: PlacementCheck
    public let hostName: String
    public let isLocal: Bool
    public private(set) var isStarting = false
    /// Why the daemon wouldn't start it, until the form changes.
    public private(set) var refusal: String?

    /// A clone this form started ended with its project there; the form may show something else by now (`shows`).
    @ObservationIgnored public var onCloned: (@MainActor (Project, ProjectClone) -> Void)?
    /// One failed.
    @ObservationIgnored public var onFailed: (@MainActor (CloneText.Failure, ProjectClone) -> Void)?

    @ObservationIgnored private let source: Source
    /// The clone this form started.
    private var ownID: String?
    /// The person went on to the form although the host still has clones to show.
    private var showsForm: Bool

    /// `address`: filled in from a link or a panel; the form shows then, whatever the host is cloning.
    public init(
        address: String = "", hostName: String, isLocal: Bool, placement: ProjectPlacement, source: Source,
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.address = address
        self.hostName = hostName
        self.isLocal = isLocal
        self.placement = placement
        self.source = source
        showsForm = !address.isEmpty
        destination = PlacementCheck(placement: placement, check: source.check, clock: clock)
        destination.update(name: repositoryName)
    }

    private var parsed: Result<CloneSource, CloneSource.Refusal> {
        do { return .success(try CloneSource(parsing: address)) } catch { return .failure(error) }
    }

    private var repositoryName: String? { try? parsed.get().name }

    public var hint: (text: String, isProblem: Bool) { CloneText.hint(address: address, source: parsed) }

    /// The clone this form started while it is there, else the host's newest that runs or failed: a failure waits here
    /// until it is dismissed.
    public var screen: Screen {
        let clones = source.clones()
        let shown = ownID.flatMap { id in clones.first { $0.id == id } } ?? (showsForm ? nil : clones.last { $0.phase != .finished })
        guard let shown, shown.phase != .finished else { return .form }
        return shown.phase == .failed ? .failed(shown) : .running(shown)
    }

    /// Whether `clone`, which just ended, is the one the person was watching here. False for a failure the host no longer
    /// has: the form is back.
    func shows(_ clone: ProjectClone) -> Bool {
        ownID == clone.id && (clone.phase == .finished || screen == .failed(clone))
    }

    public var canClone: Bool { screen == .form && !isStarting && repositoryName != nil && destination.allows }

    /// The name of the space a clone's project goes in, where there is a choice.
    func spaceName(of clone: ProjectClone) -> String? {
        placement.choices.first { $0.id == clone.space }?.name
    }

    /// The form shows (again): the location it starts at.
    public func start() async {
        await Task { await placement.loadLocation() }.value
        destination.update(name: repositoryName)
    }

    /// ↵: clones, or tries a failed clone again. False: nothing to do.
    @discardableResult public func commit() async -> Bool {
        if case .failed(let clone) = screen { return await retry(clone) }
        guard canClone, let source = try? parsed.get(), let parent = placement.location else { return false }
        return await clone(source.url, to: parent, space: placement.space)
    }

    private func clone(_ url: String, to parent: String, space: SpaceID?) async -> Bool {
        isStarting = true
        defer { isStarting = false }
        refusal = nil
        do {
            let clone = try await source.start(url, parent, space)
            ownID = clone.id
            source.follow(clone.id) { self.ended($0) }
            return true
        } catch {
            refusal = ErrorMessage.text(for: error)
            return false
        }
    }

    private func ended(_ clone: ProjectClone?) {
        guard let clone else { return }
        if clone.phase == .failed {
            onFailed?(CloneText.failure(clone, hostName: hostName, isLocal: isLocal), clone)
        } else if let project = clone.projectID.flatMap(source.project) {
            onCloned?(project, clone)
        }
    }

    /// Stops the clone; the form comes back as it was.
    public func cancel(_ clone: ProjectClone) async {
        await forget(clone)
    }

    /// Another repository while one is being cloned.
    public func cloneAnother() {
        ownID = nil
        showsForm = true
        address = ""
        destination.recheck()
    }

    /// Back from a failure: to the form, filled in with what failed, and the failure is done with.
    public func dismiss(_ clone: ProjectClone) async {
        if repositoryName == nil { address = clone.url }
        await forget(clone)
    }

    private func forget(_ clone: ProjectClone) async {
        do {
            try await source.cancel(clone.id)
            if ownID == clone.id { ownID = nil }
            showsForm = true
            refusal = nil
            destination.recheck()
        } catch {
            refusal = ErrorMessage.text(for: error)
        }
    }

    /// The same repository to the same place, whatever the form says by now.
    private func retry(_ failed: ProjectClone) async -> Bool {
        guard !isStarting else { return false }
        let started = await clone(failed.url, to: URL(fileURLWithPath: failed.path).deletingLastPathComponent().path, space: failed.space)
        // The old failure goes only once there is something in its place.
        if started { try? await source.cancel(failed.id) }
        return started
    }

    /// The location picker at where the form stands; choosing comes back with it.
    public func makePicker() -> LocationPickerModel {
        destination.makePicker(hostName: hostName, isLocal: isLocal, browse: source.browse)
    }
}

/// Asks the host whether a project called `name` can go where `placement` says, each time either changes: under the location
/// row of every form that makes a folder (#1726, #368).
@MainActor @Observable
public final class PlacementCheck {
    /// Nil while it is being asked, and without a name or location.
    public private(set) var answer: HostDestination?
    public private(set) var error: (any Error)?
    public private(set) var name: String?

    @ObservationIgnored private let placement: ProjectPlacement
    @ObservationIgnored private let check: LocationPickerModel.Check
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var asked: (name: String?, location: String?)?

    public init(
        placement: ProjectPlacement, check: @escaping LocationPickerModel.Check, clock: any Clock<Duration> = ContinuousClock(),
        debounce: Duration = .milliseconds(200)
    ) {
        self.placement = placement
        self.check = check
        self.clock = clock
        self.debounce = debounce
    }

    isolated deinit { pending?.cancel() }

    /// The project's folder name as the form has it now; asks when it or the location is another than asked about.
    public func update(name: String?) {
        self.name = name
        guard asked == nil || asked?.name != name || asked?.location != placement.location else { return }
        recheck()
    }

    /// Asks again: the folder may have changed under the same name.
    public func recheck() {
        pending?.cancel()
        (answer, error) = (nil, nil)
        asked = (name, placement.location)
        guard let name, let location = placement.location else { return }
        let opened = placement.isLocationChosen ? location : nil, check = check, clock = clock, debounce = debounce
        pending = Task { [weak self] in
            do { try await clock.sleep(for: debounce) } catch { return }
            do {
                let answer = try await check(location, name, opened)
                guard !Task.isCancelled else { return }
                self?.answer = answer
            } catch {
                guard !Task.isCancelled else { return }
                self?.error = error
            }
        }
    }

    /// The location picker at where the form stands; the location chosen there becomes the placement's.
    func makePicker(hostName: String, isLocal: Bool, browse: @escaping HostBrowserModel.Browse) -> LocationPickerModel {
        let picker = LocationPickerModel(
            location: placement.location, name: name, hostName: hostName, isLocal: isLocal, browse: browse, check: check)
        picker.onChosen = { [weak self] path in
            self?.placement.choose(location: path)
            self?.recheck()
        }
        return picker
    }

    /// The host would take it, or looks once it is confirmed.
    /// Not while the answer is about where the project went before.
    public var allows: Bool {
        guard let answer, !placement.isLocating, placement.locationError == nil, asked?.location == placement.location else { return false }
        return answer.isAvailable || answer.state == .unchecked
    }
    public var risk: FolderRisk? { answer?.risk }

    /// The line under the location; nil while there is nothing to say.
    func status(hostName: String) -> LocationPickerText.Status? {
        if let error = error ?? placement.locationError {
            return LocationPickerText.Status(text: ErrorMessage.folderText(for: error, hostName: hostName), isProblem: true)
        }
        return answer.map { LocationPickerText.status(of: $0, name: name) }
    }
}
