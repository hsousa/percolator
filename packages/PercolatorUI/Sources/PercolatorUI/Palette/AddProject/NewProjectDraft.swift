import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// Add Project's New tab (#368): a name, where the project goes (`ProjectPlacement`, shared with the other tabs) and whether
/// it starts with git. The daemon makes it.
@MainActor @Observable
public final class NewProjectDraft {
    /// What the host does for it: a `DaemonStore`'s (`init(store:)`), or a test's.
    public struct Source {
        public var create: @MainActor (_ name: String, _ parent: String, _ git: Bool, SpaceID?) async throws -> Project
        public var browse: HostBrowserModel.Browse
        public var check: LocationPickerModel.Check

        public init(
            create: @escaping @MainActor (String, String, Bool, SpaceID?) async throws -> Project, browse: @escaping HostBrowserModel.Browse,
            check: @escaping LocationPickerModel.Check
        ) {
            self.create = create
            self.browse = browse
            self.check = check
        }

        public init(store: DaemonStore) {
            self.init(
                create: { try await store.createProject(name: $0, parent: $1, git: $2, space: $3) }, browse: { try await store.browseHost(path: $0) },
                check: { try await store.checkDestination(parent: $0, name: $1, opened: $2) })
        }
    }

    public var name = "" {
        didSet {
            guard name != oldValue else { return }
            failed = nil
            destination.update(name: folderName)
        }
    }
    /// A git repository with a first commit.
    public var usesGit = true {
        didSet { if usesGit != oldValue { failed = nil } }
    }
    public let placement: ProjectPlacement
    /// Whether the project can go where it would.
    public let destination: PlacementCheck
    public let hostName: String
    public let isLocal: Bool
    public private(set) var isCreating = false
    /// Why the last try made nothing, until the name, git or location changes.
    public var failure: NewProjectText.Failure? { failed.flatMap { $0.location == placement.location ? $0.failure : nil } }
    private var failed: (location: String, failure: NewProjectText.Failure)?

    /// The project is there, in the space the form had when it was confirmed.
    @ObservationIgnored public var onCreated: (@MainActor (Project, SpaceID?) -> Void)?
    @ObservationIgnored public var onFailed: (@MainActor (NewProjectText.Failure) -> Void)?
    @ObservationIgnored private let source: Source

    public init(
        hostName: String, isLocal: Bool, placement: ProjectPlacement, source: Source, clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.hostName = hostName
        self.isLocal = isLocal
        self.placement = placement
        self.source = source
        destination = PlacementCheck(placement: placement, check: source.check, clock: clock)
    }

    /// The name without the spaces around it, as the daemon takes it; nil while there is none.
    private var folderName: String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    public var canCreate: Bool { !isCreating && folderName != nil && destination.allows }

    /// The form shows (again): the location it starts at.
    public func start() async {
        await Task { await placement.loadLocation() }.value
        destination.update(name: folderName)
    }

    /// ↵: creates the project. False: nothing to do, or it failed.
    @discardableResult public func commit() async -> Bool {
        guard canCreate, let folderName, let parent = placement.location else { return false }
        let space = placement.space
        isCreating = true
        failed = nil
        do {
            let project = try await source.create(folderName, parent, usesGit, space)
            isCreating = false
            name = ""
            onCreated?(project, space)
            return true
        } catch {
            isCreating = false
            let failure = NewProjectText.failure(error, hostName: hostName, isLocal: isLocal)
            failed = (parent, failure)
            // The folder may have been taken meanwhile.
            destination.recheck()
            onFailed?(failure)
            return false
        }
    }

    /// The location picker at where the form stands; choosing comes back with it.
    public func makePicker() -> LocationPickerModel {
        destination.makePicker(hostName: hostName, isLocal: isLocal, browse: source.browse)
    }
}

/// What New says. Pure; THE wording for Add Project and for an agent's request.
public enum NewProjectText {
    public struct Failure: Equatable, Sendable {
        /// Nil where the explanation says it all.
        public let title: String?
        public let explanation: String

        /// For an alert.
        public var summary: String { title.map { "\($0) \(explanation)" } ?? explanation }
    }

    static func gitNote(_ usesGit: Bool) -> String {
        usesGit
            ? paletteText("Starts with an empty first commit, so worktree sessions work right away.")
            : paletteText("Without git there are no worktrees, diffs or merge queue.")
    }

    /// `isLocal`: the host is This Mac.
    public static func failure(_ error: any Error, hostName: String, isLocal: Bool) -> Failure {
        guard let refusal = error as? ProtocolError, !refusal.isDemoRefusal else { return Failure(title: nil, explanation: ErrorMessage.text(for: error)) }
        switch refusal.code {
        case .gitIdentityMissing:
            let mac = isLocal ? paletteText("this Mac") : hostName
            return Failure(
                title: paletteText("Git doesn’t know who you are on \(mac)."),
                explanation: paletteText(
                    "Set user.name and user.email for the first commit, or turn off Git repository. Nothing was created."))
        // The daemon's reason is a sentence of its own.
        case .invalidRequest where !refusal.message.isEmpty: return Failure(title: nil, explanation: refusal.message)
        default: return Failure(title: nil, explanation: ErrorMessage.folderText(for: refusal, hostName: hostName))
        }
    }
}
