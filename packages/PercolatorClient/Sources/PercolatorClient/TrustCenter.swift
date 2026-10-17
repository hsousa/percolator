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

    public init(store: DaemonStore) {
        self.store = store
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
        if let status = try? await store.projectTrust(id), statuses[id] != status { statuses[id] = status }
    }

    public func refreshAll() async {
        for project in store.projects { await refresh(project.id) }
    }

    /// Approves exactly what `status` showed. The daemon refuses if the repo's commands changed since.
    public func approve(_ status: ProjectTrustStatus) async throws -> ApprovalOutcome {
        guard let hash = status.hash else { throw Failure.nothingToApprove }
        do {
            try await store.setProjectTrust(status.projectID, hash: hash)
        } catch let error as ProtocolError where error.code == .invalidRequest {
            await refresh(status.projectID)
            return .changedSinceShown
        }
        await refresh(status.projectID)
        return .approved
    }

    public func revoke(_ id: ProjectID) async throws {
        try await store.setProjectTrust(id, hash: nil)
        await refresh(id)
    }
}
