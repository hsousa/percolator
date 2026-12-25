import Foundation
import PercolatorProtocol

/// The merge queue (#1591, ADR 0061): `mergeQueues` mirrors each project's, from Welcome and `mergeQueue.updated` only. The
/// requests' answers are dropped: every change arrives as that event.
extension DaemonStore {
    /// Whether the connected daemon has merge queues: UI hides them otherwise.
    public var supportsMergeQueue: Bool { supports(method: "mergeQueue.pause") }

    /// Whether the connected daemon's projects say how their work lands (#1598).
    public var supportsLanding: Bool { (peerProtocol ?? ProtocolVersion.current) >= ProtocolVersion.landing }

    /// A project's queue; nil while it never used one.
    public func mergeQueue(of project: ProjectID) -> ProjectMergeQueue? { mergeQueues[project] }

    /// The newest landing of `session`, in the queue or not.
    public func landing(of session: Session) -> QueuedLanding? { mergeQueues[session.projectID]?.latest(of: session.id) }

    /// The approvals the person is asked for, oldest first.
    public var mergeQueueConsentRequests: [(project: ProjectID, request: MergeQueueConsentRequest)] {
        mergeQueues.values.compactMap { queue in queue.request.map { (queue.projectID, $0) } }
            .sorted { ($0.request.requestedAt, $0.request.id) < ($1.request.requestedAt, $1.request.id) }
    }

    /// An event raced by its project's removal is dropped.
    func noteMergeQueue(_ queue: ProjectMergeQueue) {
        guard project(queue.projectID) != nil else { return }
        mergeQueues[queue.projectID] = queue
    }

    /// Lets the entry being landed go back to waiting and starts none until `resumeMergeQueue`.
    public func pauseMergeQueue(_ project: ProjectID) async throws {
        try await sendToQueue(.mergeQueuePause(ProjectTarget(projectID: project)))
    }

    /// Person-only.
    public func resumeMergeQueue(_ project: ProjectID) async throws {
        try await sendToQueue(.mergeQueueResume(ProjectTarget(projectID: project)))
    }

    /// Takes one landing out of the queue. `notFound`: it left already; `sessionBusy`: its push has started.
    public func removeFromMergeQueue(_ landing: QueuedLanding) async throws {
        let params = MergeQueueRemoveParams(sessionID: landing.sessionID, entryID: landing.id)
        guard case .mergeQueueTicket = try await send(.mergeQueueRemove(params)) else { throw ClientError.unexpectedResponse }
    }

    /// The output kept of a landing, or (nil) of the last check of the target branch alone. Untrusted text.
    public func mergeQueueLog(_ project: ProjectID, entry: QueuedLanding.ID? = nil) async throws -> MergeQueueLog {
        guard case .mergeQueueLog(let log) = try await send(.mergeQueueLog(MergeQueueLogParams(projectID: project, entryID: entry))) else {
            throw ClientError.unexpectedResponse
        }
        return log
    }

    /// Allows exactly what `request` shows, with `verify` as the person left it (nil or blank: land without checks). A
    /// configured command (`isConfigured`) and the one after landing go back as they are. `notFound`: the request
    /// changed since; show the new one. `method`, `shares`: `MergeConsentAnswer.allow`.
    public func allowMergeQueue(
        _ project: ProjectID, request: MergeQueueConsentRequest, verify: String?, method: LandingMethod? = nil, shares: Bool = false
    ) async throws {
        let command = request.isConfigured ? request.verify : verify.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
        try await sendToQueue(.mergeQueueAnswerConsent(
            MergeQueueConsentAnswerParams(projectID: project, requestID: request.id, allow: true, verify: command, landed: request.landed, method: method, shares: shares)))
    }

    /// The submissions that wait for the answer go back to their sessions.
    public func declineMergeQueue(_ project: ProjectID, request: MergeQueueConsentRequest) async throws {
        try await sendToQueue(.mergeQueueAnswerConsent(MergeQueueConsentAnswerParams(projectID: project, requestID: request.id, allow: false)))
    }

    /// Withdraws the approval: nothing lands until the person allows it again.
    public func forgetMergeQueueConsent(_ project: ProjectID) async throws {
        try await sendToQueue(.mergeQueueForgetConsent(ProjectTarget(projectID: project)))
    }

    /// Whether the connected daemon keeps the project folder up to date (#1605).
    public var supportsProjectFolderUpdate: Bool { supports(method: "mergeQueue.updateFolder") }

    /// Brings the project folder up to the target branch now. `workRunning`: something runs there; `force` goes ahead
    /// anyway. Every other refusal (its message says why) stands whatever `force` says. Person-only.
    public func updateProjectFolder(_ project: ProjectID, force: Bool = false) async throws {
        try await sendToQueue(.mergeQueueUpdateFolder(MergeQueueUpdateFolderParams(projectID: project, force: force)))
    }

    /// Archive When Landed for the session's work in the queue. Person-only.
    public func setArchiveWhenLanded(_ session: SessionID, _ archives: Bool) async throws {
        try await sendToQueue(.mergeQueueSetArchiveWhenLanded(MergeQueueArchiveParams(sessionID: session, archives: archives)))
    }

    private func sendToQueue(_ request: Request) async throws {
        guard case .accepted = try await send(request) else { throw ClientError.unexpectedResponse }
    }
}
