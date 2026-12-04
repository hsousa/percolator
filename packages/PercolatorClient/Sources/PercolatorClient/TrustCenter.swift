import Foundation
import Observation
import PercolatorProtocol

/// Which checkout a trust status is judged on: the project root, or one session's workspace (its Claude project files
/// are what that session's agents launch with, #1271).
public struct TrustScope: Hashable, Sendable {
    public var projectID: ProjectID
    public var sessionID: SessionID?

    public init(projectID: ProjectID, sessionID: SessionID? = nil) {
        self.projectID = projectID
        self.sessionID = sessionID
    }
}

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

    private var statuses: [TrustScope: ProjectTrustStatus] = [:]
    @ObservationIgnored private let store: DaemonStore
    /// The newest request per scope; an answer from an older one is dropped.
    @ObservationIgnored private var generations: [TrustScope: Int] = [:]

    public init(store: DaemonStore) {
        self.store = store
        store.onProjectRemoved { [weak self] id in self?.forget(id) }
    }

    /// The project is gone: its statuses go and an answer still in flight for it is dropped.
    func forget(_ id: ProjectID) {
        for scope in Set(statuses.keys).union(generations.keys) where scope.projectID == id {
            supersede(scope)
            if statuses[scope] != nil { statuses[scope] = nil }
        }
    }

    public func status(for id: ProjectID) -> ProjectTrustStatus? { statuses[TrustScope(projectID: id)] }
    public func status(for scope: TrustScope) -> ProjectTrustStatus? { statuses[scope] }

    /// Untrusted or changed: the repo wants to run commands the person hasn't approved.
    public func needsReview(_ id: ProjectID) -> Bool { needsReview(TrustScope(projectID: id)) }

    public func needsReview(_ scope: TrustScope) -> Bool {
        switch statuses[scope]?.state {
        case .untrusted?, .changed?: true
        case .noCommands?, .trusted?, nil: false
        }
    }

    public func isTrusted(_ id: ProjectID) -> Bool { statuses[TrustScope(projectID: id)]?.state == .trusted }

    /// Asks the daemon and records its answer. A failure keeps the previous status.
    public func refresh(_ id: ProjectID) async { await refresh(TrustScope(projectID: id)) }

    public func refresh(_ scope: TrustScope) async {
        let generation = supersede(scope)
        guard let status = try? await store.projectTrust(scope.projectID, session: scope.sessionID), generations[scope] == generation
        else { return }
        if statuses[scope] != status { statuses[scope] = status }
    }

    public func refreshAll() async {
        for project in store.projects { await refresh(project.id) }
        for scope in statuses.keys where scope.sessionID != nil { await refresh(scope) }
    }

    /// Approves exactly what `status` showed (for `session`'s workspace when given). The daemon refuses if the repo's
    /// commands changed since.
    public func approve(_ status: ProjectTrustStatus, session: SessionID? = nil) async throws -> ApprovalOutcome {
        guard let hash = status.hash else { throw Failure.nothingToApprove }
        let scope = TrustScope(projectID: status.projectID, sessionID: session)
        supersede(scope)
        do {
            try await store.setProjectTrust(status.projectID, hash: hash, session: session)
        } catch let error as ProtocolError where error.code == .invalidRequest {
            await refresh(scope)
            // Only a different hash explains the refusal as "changed since shown"; any other refusal is the error.
            guard let current = statuses[scope], current.hash != hash else { throw error }
            return .changedSinceShown
        }
        await refreshProject(status.projectID)
        return .approved
    }

    /// One Claude project file of `id`'s review (in `session`'s workspace when given), now and as last approved (#744):
    /// fetched when the person opens it.
    public func file(_ file: String, of id: ProjectID, session: SessionID? = nil) async throws -> TrustFile {
        try await store.projectTrustFile(id, file: file, session: session)
    }

    public func revoke(_ id: ProjectID) async throws {
        supersede(TrustScope(projectID: id))
        try await store.setProjectTrust(id, hash: nil)
        await refreshProject(id)
    }

    /// An approval or revoke changes every checkout's status of the project: the root's and each session's known here.
    private func refreshProject(_ id: ProjectID) async {
        await refresh(TrustScope(projectID: id))
        for scope in statuses.keys where scope.projectID == id && scope.sessionID != nil { await refresh(scope) }
    }

    /// Marks every request in flight for `scope` as out of date and returns the new generation.
    @discardableResult
    private func supersede(_ scope: TrustScope) -> Int {
        let next = (generations[scope] ?? 0) + 1
        generations[scope] = next
        return next
    }
}
