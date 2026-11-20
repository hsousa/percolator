import Foundation
import Observation
import PercolatorProtocol

/// What the app knows about each project's repo-committed commands: the daemon's latest answer, plus approve and
/// revoke. The daemon evaluates the repo's files when asked and pushes nothing when they change, so callers refresh at
/// the moments that matter (selecting a session, the window becoming active, connecting).
@MainActor @Observable
public final class TrustCenter {
    public enum Failure: Error, Equatable, Sendable {
        /// The status has no hash: the repo commits nothing that needs approval.
        case nothingToApprove
    }

    public enum ApprovalOutcome: Equatable, Sendable {
        case approved
        /// The repo's commands changed after they were shown; the daemon refused, and the new status is loaded.
        case changedSinceShown
    }

    public private(set) var statuses: [ProjectID: ProjectTrustStatus] = [:]
    @ObservationIgnored private let store: DaemonStore
    /// The newest request per project; an answer from an older one is dropped.
    @ObservationIgnored private var generations: [ProjectID: Int] = [:]

    public init(store: DaemonStore) {
        self.store = store
        store.onProjectRemoved { [weak self] id in self?.forget(id) }
    }

    /// The project is gone: its status goes and an answer still in flight for it is dropped.
    func forget(_ id: ProjectID) {
        supersede(id)
        if statuses[id] != nil { statuses[id] = nil }
    }

    public func status(for id: ProjectID) -> ProjectTrustStatus? { statuses[id] }

    /// Untrusted or changed: the repo wants to run commands the person hasn't approved.
    public func needsReview(_ id: ProjectID) -> Bool {
        switch statuses[id]?.state {
        case .untrusted?, .changed?: true
        case .noCommands?, .trusted?, nil: false
        }
    }

    public func isTrusted(_ id: ProjectID) -> Bool { statuses[id]?.state == .trusted }

    /// Asks the daemon and records its answer. A failure keeps the previous status.
    public func refresh(_ id: ProjectID) async {
        let generation = supersede(id)
        guard let status = try? await store.projectTrust(id), generations[id] == generation else { return }
        if statuses[id] != status { statuses[id] = status }
    }

    public func refreshAll() async {
        for project in store.projects { await refresh(project.id) }
    }

    /// Approves exactly what `status` showed. The daemon refuses if the repo's commands changed since.
    public func approve(_ status: ProjectTrustStatus) async throws -> ApprovalOutcome {
        guard let hash = status.hash else { throw Failure.nothingToApprove }
        supersede(status.projectID)
        do {
            try await store.setProjectTrust(status.projectID, hash: hash)
        } catch let error as ProtocolError where error.code == .invalidRequest {
            await refresh(status.projectID)
            // Only a different hash explains the refusal as "changed since shown"; any other refusal is the error.
            guard let current = statuses[status.projectID], current.hash != hash else { throw error }
            return .changedSinceShown
        }
        await refresh(status.projectID)
        return .approved
    }

    /// One Claude project file of `id`'s review, now and as last approved (#744): fetched when the person opens it.
    public func file(_ file: String, of id: ProjectID) async throws -> TrustFile {
        try await store.projectTrustFile(id, file: file)
    }

    public func revoke(_ id: ProjectID) async throws {
        supersede(id)
        try await store.setProjectTrust(id, hash: nil)
        await refresh(id)
    }

    /// Marks every request in flight for `id` as out of date and returns the new generation.
    @discardableResult
    private func supersede(_ id: ProjectID) -> Int {
        let next = (generations[id] ?? 0) + 1
        generations[id] = next
        return next
    }
}
