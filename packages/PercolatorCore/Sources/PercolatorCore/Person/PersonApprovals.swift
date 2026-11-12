import Foundation
import PercolatorProtocol

/// Open `person.approval`s (ADR 0005, #490): a person-only request from a local client that isn't the person waits here
/// for the person's Allow once / Deny. One asker per approval; the first answer wins; it ends unanswered after `lifetime`
/// (injected clock), when its asker disconnects, or when the asking task is cancelled. Every announced approval gets
/// exactly one `person.approval.resolved`; events go out in order through one serial chain.
actor PersonApprovals {
    static let lifetime: Duration = .seconds(60)
    /// Open approvals one connection may hold; one more is denied at once (an asker can't flood the person's prompts).
    static let maxPendingPerAsker = 4
    /// Open approvals across all connections (#528): N connections can't stack 4N prompts on the person.
    static let maxPending = 8
    typealias Publish = @Sendable (Event) async -> Void

    enum Outcome: Equatable, Sendable {
        case allowed, denied, expired, askerGone, tooMany
    }

    private struct Pending {
        var request: PersonApprovalRequest
        var asker: UUID
        var continuation: CheckedContinuation<Outcome, Never>
        var timeout: Task<Void, Never>?
    }

    private let publish: Publish
    private let clock: any Clock<Duration>
    private let now: @Sendable () -> Date
    private let lifetime: Duration
    private var pending: [String: Pending] = [:]
    private var order: [String] = []
    private var tail: Task<Void, Never>?
    /// Askers whose connection ended: a late `ask` from one (its request was still being classified) ends at once.
    private var gone: Set<UUID> = []

    init(publish: @escaping Publish, clock: any Clock<Duration> = ContinuousClock(), now: @escaping @Sendable () -> Date = { Date() },
         lifetime: Duration = PersonApprovals.lifetime) {
        self.publish = publish
        self.clock = clock
        self.now = now
        self.lifetime = lifetime
    }

    /// Open approvals in arrival order (replayed to a client that says hello later; it dedupes by id).
    func pendingRequests() -> [PersonApprovalRequest] {
        order.compactMap { pending[$0]?.request }
    }

    var count: Int { pending.count }

    /// Raises an approval for `asker` and waits for its end. Registration and the `requested` event happen in one actor
    /// turn, so an answer or expiry can't precede the announcement.
    func ask(summary: String, origin: String, provenance: String? = nil, asker: UUID) async -> Outcome {
        if gone.contains(asker) { return .askerGone }
        guard pending.count < Self.maxPending else { return .tooMany }
        guard pending.values.filter({ $0.asker == asker }).count < Self.maxPendingPerAsker else { return .tooMany }
        let request = PersonApprovalRequest(
            id: UUID().uuidString, summary: summary, origin: origin, provenance: provenance,
            expiresAt: now().addingTimeInterval(lifetime / .seconds(1))
        )
        let id = request.id
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Outcome, Never>) in
                if Task.isCancelled {
                    continuation.resume(returning: .askerGone)
                    return
                }
                pending[id] = Pending(request: request, asker: asker, continuation: continuation, timeout: startTimeout(id))
                order.append(id)
                emit(.personApprovalRequested(request))
            }
        } onCancel: {
            Task { await self.resolve(id, .askerGone) }
        }
    }

    /// The person's answer; false when no approval has `id` (unknown, answered, expired or dropped).
    func answer(id: String, allow: Bool) -> Bool {
        resolve(id, allow ? .allowed : .denied)
    }

    /// Ends every approval `asker` holds (its connection closed).
    func askerGone(_ asker: UUID) {
        gone.insert(asker)
        for id in order where pending[id]?.asker == asker { resolve(id, .askerGone) }
    }

    /// The connection is fully drained: nothing more can ask for it.
    func forgetAsker(_ asker: UUID) {
        gone.remove(asker)
    }

    /// Waits until every event emitted so far is published (tests).
    func flush() async {
        await tail?.value
    }

    @discardableResult
    private func resolve(_ id: String, _ outcome: Outcome) -> Bool {
        guard let entry = pending.removeValue(forKey: id) else { return false }
        order.removeAll { $0 == id }
        entry.timeout?.cancel()
        entry.continuation.resume(returning: outcome)
        emit(.personApprovalResolved(id))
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
