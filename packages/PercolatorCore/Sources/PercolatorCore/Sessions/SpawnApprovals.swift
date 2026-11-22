import Foundation
import PercolatorProtocol

/// Open spawn approvals (#699, ADR 0012): an agent's `session.spawn` without a usable budget waits here for the person's
/// Allow once / Allow up to N / Deny. One asking session per approval; the first answer wins; it ends unanswered after
/// `lifetime` (injected clock) or when the asking task is cancelled (the tool connection went away). Every announced
/// approval gets exactly one `session.spawnApproval.resolved`; events go out in order through one serial chain.
actor SpawnApprovals {
    /// Under Codex's 60 s tool timeout (it ignores cancellation): the answer reaches the tool before that.
    static let lifetime: Duration = .seconds(45)
    /// Open approvals one session may hold, and across all sessions: more is refused at once (`tooMany`).
    static let maxPendingPerSession = 2
    static let maxPending = 8
    typealias Publish = @Sendable (Event) async -> Void

    enum Outcome: Equatable, Sendable {
        case once
        case budget(max: Int, maxConcurrent: Int)
        case denied, expired, askerGone, tooMany
    }

    private struct Pending {
        var request: SpawnApprovalRequest
        var continuation: CheckedContinuation<Outcome, Never>
        var timeout: Task<Void, Never>?
        var asker: UUID?
    }

    private let publish: Publish
    private let clock: any Clock<Duration>
    private let now: @Sendable () -> Date
    private let lifetime: Duration
    private var pending: [String: Pending] = [:]
    private var order: [String] = []
    private var tail: Task<Void, Never>?

    init(publish: @escaping Publish, clock: any Clock<Duration> = ContinuousClock(), now: @escaping @Sendable () -> Date,
         lifetime: Duration = SpawnApprovals.lifetime) {
        self.publish = publish
        self.clock = clock
        self.now = now
        self.lifetime = lifetime
    }

    /// Open approvals in arrival order (replayed to a client that says hello later; it dedupes by id).
    func pendingRequests() -> [SpawnApprovalRequest] {
        order.compactMap { pending[$0]?.request }
    }

    /// Raises an approval for `session` and waits for its end. Registration and the `requested` event happen in one actor
    /// turn, so an answer or expiry can't precede the announcement.
    func ask(session: SessionID, sessionName: String, promptExcerpt: String, workspace: String, asker: UUID? = nil) async -> Outcome {
        guard pending.count < Self.maxPending else { return .tooMany }
        guard pending.values.filter({ $0.request.sessionID == session }).count < Self.maxPendingPerSession else { return .tooMany }
        let request = SpawnApprovalRequest(
            id: UUID().uuidString, sessionID: session, sessionName: sessionName, promptExcerpt: promptExcerpt, workspace: workspace,
            expiresAt: now().addingTimeInterval(lifetime / .seconds(1))
        )
        let id = request.id
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Outcome, Never>) in
                if Task.isCancelled {
                    continuation.resume(returning: .askerGone)
                    return
                }
                pending[id] = Pending(request: request, continuation: continuation, timeout: startTimeout(id), asker: asker)
                order.append(id)
                emit(.spawnApprovalRequested(request))
            }
        } onCancel: {
            Task { await self.resolve(id, .askerGone) }
        }
    }

    /// The asking tool connection ended: its open approvals end now (`askerGone`), so a late Allow can't spawn for nobody.
    func askerGone(_ asker: UUID) {
        for id in order where pending[id]?.asker == asker { resolve(id, .askerGone) }
    }

    /// The person's answer; false when no approval has `id` (unknown, answered, expired or dropped). A budget answer must be
    /// valid (`SpawnBudget.isValid`), else `invalidRequest` and the approval stays open.
    func answer(id: String, _ answer: SpawnApprovalAnswer) throws -> Bool {
        switch answer {
        case .allowOnce: return resolve(id, .once)
        case .deny: return resolve(id, .denied)
        case .allowBudget(let max, let maxConcurrent):
            guard SpawnBudget(max: max, maxConcurrent: maxConcurrent).isValid else {
                throw ProtocolError(code: .invalidRequest, message: "A spawn budget needs 1...\(SpawnBudget.ceiling) sessions, no more concurrent than that")
            }
            return resolve(id, .budget(max: max, maxConcurrent: maxConcurrent))
        }
    }

    @discardableResult
    private func resolve(_ id: String, _ outcome: Outcome) -> Bool {
        guard let entry = pending.removeValue(forKey: id) else { return false }
        order.removeAll { $0 == id }
        entry.timeout?.cancel()
        entry.continuation.resume(returning: outcome)
        emit(.spawnApprovalResolved(id))
        return true
    }

    private func emit(_ event: Event) {
        let previous = tail
        let publish = publish
        tail = Task {
            await previous?.value
            await publish(event)
        }
    }

    private func startTimeout(_ id: String) -> Task<Void, Never> {
        let clock = clock, lifetime = lifetime
        return Task {
            do { try await clock.sleep(for: lifetime) } catch { return }
            self.resolve(id, .expired)
        }
    }
}
