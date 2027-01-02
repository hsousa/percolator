import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// A project an agent asked for as the person answers it (#1732, ADR 0078): what the agent suggests, in values the person can
/// change, then Allow (what the card shows, and only that) or Deny. Never expires. Kept per request in `AgentSurfaceState`,
/// so what was changed outlives a look at another chat.
@MainActor @Observable
public final class ProjectRequestModel {
    public static let armDelay: Duration = .seconds(1)

    public enum Choice: Sendable { case allow, deny }

    /// What the host does for it: a `DaemonStore`'s (`init(store:)`), or a test's.
    public struct Source {
        public var answer: @MainActor (ProjectRequestAnswerParams) async throws -> Void
        public var clones: @MainActor () -> [ProjectClone]
        public var cancelClone: @MainActor (String) async throws -> Void
        public var browse: HostBrowserModel.Browse
        public var check: LocationPickerModel.Check

        public init(
            answer: @escaping @MainActor (ProjectRequestAnswerParams) async throws -> Void, clones: @escaping @MainActor () -> [ProjectClone],
            cancelClone: @escaping @MainActor (String) async throws -> Void, browse: @escaping HostBrowserModel.Browse,
            check: @escaping LocationPickerModel.Check
        ) {
            self.answer = answer
            self.clones = clones
            self.cancelClone = cancelClone
            self.browse = browse
            self.check = check
        }

        public init(store: DaemonStore) {
            self.init(
                answer: { try await store.answerProjectRequest($0) }, clones: { store.projectClones },
                cancelClone: { try await store.cancelClone($0) }, browse: { try await store.browseHost(path: $0) },
                check: { try await store.checkDestination(parent: $0, name: $1, opened: $2) })
        }
    }

    /// Why nothing came of the last Allow.
    public struct Problem: Equatable, Sendable {
        public var title: String?
        public var explanation: String
        /// What to run on the host first.
        public var commands: [String] = []
        public var detail: String?
    }

    public private(set) var pending: PendingProjectRequest
    /// The project's name. For a folder or a clone only where the agent suggested one; emptied, the detected one stands.
    public var name: String {
        didSet {
            guard name != oldValue else { return }
            failed = nil
            destination.update(name: folderName)
        }
    }
    /// A new project starts with a git repository.
    public var usesGit = true {
        didSet { if usesGit != oldValue { failed = nil } }
    }
    public let placement: ProjectPlacement
    /// Whether a cloned or new project can go where it would.
    public let destination: PlacementCheck
    public let hostName: String
    /// The host is This Mac.
    public let isLocal: Bool
    public private(set) var isArmed = false
    public private(set) var isWorking = false
    /// The daemon refused the answer as not the person's (`personRequired`).
    public private(set) var notThePerson = false
    private var failed: (location: String?, problem: Problem)?

    @ObservationIgnored private let source: Source

    public init(
        pending: PendingProjectRequest, hostName: String, isLocal: Bool, placement: ProjectPlacement, source: Source,
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.pending = pending
        self.hostName = hostName
        self.isLocal = isLocal
        self.placement = placement
        self.source = source
        name = pending.request.name ?? ""
        destination = PlacementCheck(placement: placement, check: source.check, clock: clock)
        destination.update(name: folderName)
    }

    private var request: ProjectRequest { pending.request }
    private var clonedFrom: CloneSource? { request.url.flatMap { try? CloneSource(parsing: $0) } }
    private var trimmedName: String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }
    /// The folder a cloned or new project gets.
    private var folderName: String? {
        switch request.kind {
        case .folder: nil
        case .clone: clonedFrom?.name
        case .create: trimmedName
        }
    }

    /// The daemon's copy changed. Another folder than the card showed is a new question: Allow waits again.
    public func update(_ pending: PendingProjectRequest) {
        guard pending != self.pending else { return }
        let old = request
        self.pending = pending
        if request.path != old.path { isArmed = false }
        // Allowed on another device: what was allowed there, except what the person changed here.
        if (request.name, request.space, request.parent) != (old.name, old.space, old.parent) {
            if name == old.name ?? "" { name = request.name ?? "" }
            placement.adopt(space: request.space, location: request.parent)
        }
        // Tried meanwhile, here or on another device: the folder may have changed under the same name.
        if old.state == .working, request.isPending { destination.recheck() }
    }

    /// The card's buttons arm again when it asks about something else.
    public var armKey: String { "\(pending.id)|\(request.path ?? "")" }
    public func arm() { isArmed = true }

    /// The card shows: the location it starts at.
    public func start() async {
        guard makesFolder else { return }
        await Task { await placement.loadLocation() }.value
        destination.update(name: folderName)
    }

    // MARK: What the card says

    public var makesFolder: Bool { request.kind != .folder }
    public var isNew: Bool { request.kind == .create }
    public var showsName: Bool { isNew || request.name != nil }

    public var eyebrow: String {
        isLocal
            ? String(localized: "New project · from “\(pending.sessionName)”", bundle: #bundle)
            : String(localized: "New project · from “\(pending.sessionName)” on \(hostName)", bundle: #bundle)
    }

    /// Never the agent's words: they are marked as its own (`reason`).
    public var title: String {
        switch request.kind {
        case .folder: String(localized: "Add a folder as a project?", bundle: #bundle)
        case .clone: String(localized: "Clone and add a project?", bundle: #bundle)
        case .create: String(localized: "Create a project?", bundle: #bundle)
        }
    }

    public var reason: String { String(localized: "As described by the agent: \(request.reason)", bundle: #bundle) }

    /// The folder to add, in full.
    public var folder: String? { request.path }
    /// What gets cloned, as `CloneSource` reads it, and git's address for it where the title is shorter.
    public var repository: (title: String, url: String?)? {
        guard request.kind == .clone else { return nil }
        guard let source = clonedFrom else { return (request.url ?? "", nil) }
        return (source.title, source.title == source.url ? nil : source.url)
    }

    public var footnote: String {
        String(
            localized: "Allow adds this project only. Sessions in it follow its own approval, and its commands wait until you trust them.",
            bundle: #bundle)
    }

    // MARK: Being added

    /// It was allowed, here or elsewhere, and isn't there yet.
    public var isAdding: Bool { isWorking || !request.isPending }
    /// The clone that runs for it.
    public var clone: ProjectClone? { request.cloneID.flatMap { id in source.clones().first { $0.id == id } } }
    public var progress: String {
        if let clone { return CloneText.progress(clone) }
        return isNew ? String(localized: "Creating the project…", bundle: #bundle) : String(localized: "Adding the project…", bundle: #bundle)
    }
    public var canCancel: Bool { clone.map { $0.isRunning && $0.phase != .adding } ?? false }

    public func cancelClone() async {
        guard canCancel, let clone else { return }
        do { try await source.cancelClone(clone.id) } catch { failed = (placement.location, Problem(explanation: ErrorMessage.text(for: error))) }
    }

    // MARK: Answering

    /// Until the name, git or location changes: a failure belongs to the location it was for.
    public var problem: Problem? {
        if notThePerson { return Problem(explanation: PersonVerification.refusal) }
        if let failed, failed.location == placement.location { return failed.problem }
        guard request.isPending, let failure = request.failure, let parent = request.parent, parent == placement.location else { return nil }
        let clone = ProjectClone(
            id: pending.id, url: request.url ?? "", path: URL(fileURLWithPath: parent).appending(path: folderName ?? "").path, phase: .failed, failure: failure)
        let text = CloneText.failure(clone, hostName: hostName, isLocal: isLocal)
        return Problem(title: text.title, explanation: text.explanation + (text.hasLeftover ? " \(text.leftover)" : ""), commands: text.commands, detail: text.detail)
    }

    public var canDeny: Bool { isArmed && !isAdding && !notThePerson }
    public var canAllow: Bool { canDeny && (!isNew || trimmedName != nil) && (!makesFolder || destination.allows) }

    /// Sends the answer, an Allow with what the card shows now. Nothing while the card isn't armed or one is under way.
    public func answer(_ choice: Choice) async {
        guard choice == .allow ? canAllow : canDeny else { return }
        let location = makesFolder ? placement.location : nil
        var params = ProjectRequestAnswerParams(sessionID: pending.sessionID, requestID: pending.id, answer: .deny)
        if choice == .allow {
            params = ProjectRequestAnswerParams(
                sessionID: pending.sessionID, requestID: pending.id, answer: .allow, path: request.path, name: trimmedName, space: placement.space,
                parent: location, git: isNew ? usesGit : nil)
        }
        isWorking = true
        failed = nil
        defer { isWorking = false }
        do {
            try await source.answer(params)
        } catch let error as ProtocolError where error.code == .notFound {
            // Answered elsewhere, or its session is gone: the upsert ends the card.
        } catch let error as ProtocolError where error.code == .personRequired {
            notThePerson = true
        } catch {
            let failure = NewProjectText.failure(error, hostName: hostName, isLocal: isLocal)
            failed = (placement.location, Problem(title: failure.title, explanation: failure.explanation))
            if makesFolder { destination.recheck() }
        }
    }

    /// The location picker at where the card stands; choosing comes back with it, and allows nothing.
    public func makePicker() -> LocationPickerModel {
        destination.makePicker(hostName: hostName, isLocal: isLocal, browse: source.browse)
    }
}

/// What an agent's surface shows about the projects its session asks for (#1732). Empty by default: a host without them.
public struct AgentProjectRequests {
    public var pending: [PendingProjectRequest]
    /// The card's model; called once per request and window (`AgentSurfaceState.projectRequest`).
    var makeModel: (@MainActor (PendingProjectRequest) -> ProjectRequestModel)?
    /// This Mac's privacy pane, for a folder that can't be read.
    var openPrivacySettings: (@MainActor () -> Void)?

    public init(
        pending: [PendingProjectRequest] = [], makeModel: (@MainActor (PendingProjectRequest) -> ProjectRequestModel)? = nil,
        openPrivacySettings: (@MainActor () -> Void)? = nil
    ) {
        self.pending = makeModel == nil ? [] : pending
        self.makeModel = makeModel
        self.openPrivacySettings = openPrivacySettings
    }

    @MainActor public init(
        store: DaemonStore, sessionID: SessionID, hostName: String, isLocal: Bool, openPrivacySettings: (@MainActor () -> Void)? = nil
    ) {
        self.init(
            pending: store.projectRequests.filter { $0.sessionID == sessionID },
            makeModel: { pending in
                let asking = store.session(pending.sessionID)?.projectID
                let placement = ProjectPlacement(
                    store: store,
                    suggested: {
                        if let space = pending.request.space, store.sidebar.spaces.contains(where: { $0.id == space }) { return space }
                        return asking.flatMap { store.sidebar.space(containing: $0) } ?? store.sidebar.spaces.first?.id
                    },
                    suggestedLocation: pending.request.parent)
                return ProjectRequestModel(
                    pending: pending, hostName: hostName, isLocal: isLocal, placement: placement, source: ProjectRequestModel.Source(store: store))
            },
            openPrivacySettings: isLocal ? openPrivacySettings : nil)
    }
}
