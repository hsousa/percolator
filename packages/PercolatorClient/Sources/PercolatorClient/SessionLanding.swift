import Foundation
import PercolatorProtocol

/// One submission in a project's merge queue as the apps show it (#1592, ADR 0061): in a sidebar row, above the composer
/// and on the project page. Pure, from the project's queue; the words are PercolatorUI's (`MergeQueueWords`).
public struct SessionLanding: Equatable, Sendable, Identifiable {
    public enum Phase: Equatable, Sendable {
        /// Waits its turn; `place` counts from 1, the one being landed included.
        case waiting(place: Int)
        /// Waits for the person to approve landing in this project.
        case needsApproval
        /// Held back with nothing to approve: the daemon couldn't read how the project lands.
        case held
        case rebasing, verifying, pushing
    }

    /// What a paused queue says in the sessions waiting in it.
    public struct Pause: Equatable, Sendable {
        /// One line, daemon-worded; nil for the person's own pause.
        public let message: String?
        /// The person's own pause is no problem.
        public var isProblem: Bool { message != nil }

        init(_ info: MergeQueuePauseInfo) {
            message = info.reason == .person ? nil : info.message
        }
    }

    /// The entry's id.
    public let id: String
    public let sessionID: SessionID
    public let projectID: ProjectID
    public let phase: Phase
    /// Where it lands (`main`); nil while the queue names no target.
    public let branch: String?
    /// When its run started; nil before.
    public let startedAt: Date?
    /// The approval it waits for also asks how work lands (ADR 0065).
    public let asksMethod: Bool
    /// Why the queue stands still; nil while it runs.
    public let pause: Pause?
    /// The person chose Archive When Landed.
    public let archivesSession: Bool

    /// Nil for an entry that left the queue.
    public init?(_ entry: QueuedLanding, in queue: ProjectMergeQueue) {
        switch entry.state {
        case .waiting where entry.awaitsConsent == true: phase = queue.request == nil ? .held : .needsApproval
        case .waiting:
            // Entries held for an approval don't take a turn: they have no place.
            let turns = queue.entries.filter { $0.awaitsConsent != true }
            guard let index = turns.firstIndex(where: { $0.id == entry.id }) else { return nil }
            phase = .waiting(place: index + 1)
        case .rebasing: phase = .rebasing
        case .verifying: phase = .verifying
        case .pushing: phase = .pushing
        case .landed, .returned, .removed: return nil
        }
        id = entry.id
        sessionID = entry.sessionID
        projectID = queue.projectID
        branch = phase == .needsApproval
            ? queue.request?.destination.branch ?? queue.consent?.destination.branch
            : queue.consent?.destination.branch
        asksMethod = phase == .needsApproval && queue.request?.asksMethod == true
        startedAt = entry.startedAt
        pause = queue.pause.map(Pause.init)
        archivesSession = entry.archivesSession == true
    }

    public var isPaused: Bool { pause != nil }

    /// It is being landed now. A push whose answer never came keeps its phase while the paused queue waits for the person.
    public var isRunning: Bool {
        guard !isPaused else { return false }
        return switch phase {
        case .rebasing, .verifying, .pushing: true
        case .waiting, .needsApproval, .held: false
        }
    }

    /// A started push can't be taken back.
    public var canRemove: Bool { phase != .pushing }

    /// Its commands may have left output.
    public var hasLog: Bool { startedAt != nil }
}

/// A project's approval for its merge queue that waits for the person, shown in the session whose submission raised it.
public struct PendingMergeConsent: Hashable, Sendable, Identifiable {
    public let projectID: ProjectID
    public let projectName: String
    public let request: MergeQueueConsentRequest
    /// Shown in a session held back too, whose submission came after the one asking.
    public var isBehindAnother = false

    public init(projectID: ProjectID, projectName: String, request: MergeQueueConsentRequest) {
        self.projectID = projectID
        self.projectName = projectName
        self.request = request
    }

    /// Another command or target is another request: a card shown for this one never answers that one.
    public var id: String { "\(projectID.description)-\(request.id)" }
}

/// An approval card as the person left it.
public struct MergeConsentDraft: Equatable, Sendable {
    /// The command they typed; nil: untouched.
    public var verify: String?
    /// How work lands, where the card asks (ADR 0065).
    public var method = LandingMethod.queue
    /// That choice is for everyone who works on the project.
    public var shares = false

    public init() {}
}

/// What the person changed on approval cards, by request (`PendingMergeConsent.id`): THE home of the edit, so a card
/// drawn again, in another session or window, never falls back to the agent's proposal. In memory; gone with its request.
@MainActor @Observable
public final class MergeConsentDrafts {
    private var drafts: [PendingMergeConsent.ID: MergeConsentDraft] = [:]

    public init() {}

    public subscript(_ id: PendingMergeConsent.ID) -> MergeConsentDraft {
        get { drafts[id] ?? MergeConsentDraft() }
        set { drafts[id] = newValue }
    }

    func keep(_ ids: Set<PendingMergeConsent.ID>) {
        guard drafts.keys.contains(where: { !ids.contains($0) }) else { return }
        drafts = drafts.filter { ids.contains($0.key) }
    }
}

/// The person's answer to a `PendingMergeConsent`.
public enum MergeConsentAnswer: Equatable, Sendable {
    /// `verify`: the command as the person left it; nil: land without checks. `method` and `shares`: only where the request
    /// `asksMethod`; with a method other than the queue nothing else is approved.
    case allow(verify: String?, method: LandingMethod? = nil, shares: Bool = false)
    case decline
}

extension DaemonStore {
    /// The session's work in the queue, the one being pushed first; nil when none is. Reading it follows this session only.
    public func queuedLanding(of session: SessionID) -> SessionLanding? { landingCells[session] }

    /// The approval that holds `session`'s submission back. Reading it follows this session only.
    public func mergeConsent(for session: SessionID) -> PendingMergeConsent? {
        guard var pending = consentCells[session] else { return nil }
        if pending.request.sessionID != session { pending.isBehindAnother = true }
        return pending
    }

    /// The approval a project's queue asks for.
    public func mergeConsent(in project: ProjectID) -> PendingMergeConsent? {
        guard let request = mergeQueues[project]?.request, let name = self.project(project)?.name else { return nil }
        return PendingMergeConsent(projectID: project, projectName: name, request: request)
    }

    /// `session`'s children with work in the queue, by name (`ArchiveFlow.request(queuedChildren:)`).
    public func queuedChildren(of session: SessionID) -> [ArchiveChild] {
        sessions.filter { $0.parentID == session && $0.status != .archived && queuedLanding(of: $0.id) != nil }
            .map { ArchiveChild(sessionID: $0.id, name: $0.name) }
    }

    public func answerMergeConsent(_ pending: PendingMergeConsent, _ answer: MergeConsentAnswer) async throws {
        switch answer {
        case .allow(let verify, let method, let shares):
            try await allowMergeQueue(pending.projectID, request: pending.request, verify: verify, method: method, shares: shares)
        case .decline: try await declineMergeQueue(pending.projectID, request: pending.request)
        }
    }

    /// Takes what a row or line shows out of the queue; one that left meanwhile is no error.
    public func removeFromMergeQueue(_ landing: SessionLanding) async throws {
        guard let entry = mergeQueue(of: landing.projectID)?.entries.first(where: { $0.id == landing.id }) else { return }
        do { try await removeFromMergeQueue(entry) } catch let error as ProtocolError where error.code == .notFound {}
    }

    /// Brings the per-session cells in line with `mergeQueues` and the projects' names.
    func refreshLandings() {
        var landings: [SessionID: SessionLanding] = [:]
        var consents: [SessionID: PendingMergeConsent] = [:]
        for queue in mergeQueues.values {
            for entry in queue.entries where landings[entry.sessionID] == nil {
                landings[entry.sessionID] = SessionLanding(entry, in: queue)
            }
            // One request per project, the oldest submission's: any session held back by it can answer it.
            if let pending = mergeConsent(in: queue.projectID) {
                consents[pending.request.sessionID] = pending
                for entry in queue.entries where entry.awaitsConsent == true { consents[entry.sessionID] = pending }
            }
        }
        let approvals = Set(landings.filter { $0.value.phase == .needsApproval }.keys)
        if approvals != landingApprovals { landingApprovals = approvals }
        landingCells.updateAll { landings[$0] }
        for (id, landing) in landings { landingCells.set(id, landing) }
        consentCells.updateAll { consents[$0] }
        for (id, consent) in consents { consentCells.set(id, consent) }
        mergeConsentDrafts.keep(Set(consents.values.map(\.id)))
    }
}
