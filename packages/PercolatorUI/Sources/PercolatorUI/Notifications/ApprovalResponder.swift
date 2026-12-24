import os
import PercolatorClient
import PercolatorProtocol

/// Something that answers a pending request (`DaemonStore`); a seam for tests.
@MainActor
public protocol ApprovalAnswering {
    func respondToPending(session: SessionID, agent: AgentID, requestID: String, decision: PermissionDecision) async throws -> PendingResponse
    /// The id of the request `agent` waits on now (any kind; nil agent: the session's first), nil when none.
    func currentRequestID(session: SessionID, agent: AgentID?) -> String?
    /// A Reply's text to `agent` holding `requestID`, declining it (`DaemonStore.replyToPending`, #438).
    func replyToPending(session: SessionID, agent: AgentID, requestID: String, text: String) async throws -> PendingResponse
    /// A person approval's answer (#482).
    func answerPersonApproval(_ id: String, allow: Bool) async throws
    /// Waits up to `timeout` for the store to have a snapshot; true once it has.
    func waitUntilLoaded(timeout: Duration) async -> Bool
}

extension DaemonStore: ApprovalAnswering {
    public func waitUntilLoaded(timeout: Duration) async -> Bool { await waitUntilConnected(timeout: timeout) }
}

/// Answers a notification's Allow / Deny, Reply or Allow Once / Deny on the right host's store (#438), the app in front
/// or woken in the background for it (#1130: suspended or killed, a pushed notification's action).
///
/// - Link: the host's link is held for the answer (`hold`, iOS `HostsLifecycle.holdLink`: started in the background,
///   closed again once answered) and released whatever happens.
/// - Budget: loading the store (waited for when it has no snapshot yet), the answer and its ack together get `budget`
///   on `clock`; past it the answer is given up (iOS gives a background action about 30 s).
/// - Outcome: answered → the delivered notification goes unless a newer request is pending now (a stale tap must not
///   delete it). Answered elsewhere (`.stale`) → same, plus a follow-up "Already answered elsewhere." (none while a newer
///   request is pending: its own notification shows). Unreachable (not loaded within the budget) or refused → a
///   follow-up "Couldn't reach <host>. Tap to answer." / "Couldn't answer on <host>. …" in its agent's turn
///   notification slot (`NotificationContent.followUp`: no actions, a tap opens the session, read with it). A person
///   approval (no session to open) only logs a failure and keeps its notification. An unknown host does nothing.
@MainActor
public struct ApprovalResponder {
    public let resolve: @MainActor (HostRef) -> (any ApprovalAnswering)?
    public let center: any NotificationPosting
    public let hold: @MainActor (HostRef) -> HostLinkHold?
    public let hostName: @MainActor (HostRef) -> String?
    public let clock: any Clock<Duration>
    public let budget: Duration
    private static let log = Logger(subsystem: "dev.percolator.ui", category: "notifications")

    /// What became of one answer.
    enum Outcome: Equatable, Sendable {
        case sent
        /// Answered elsewhere (or replaced by a newer request).
        case stale
        /// The store didn't load within the budget, or the ack never came.
        case unreachable
        /// The host refused it.
        case failed
    }

    public init(
        resolve: @escaping @MainActor (HostRef) -> (any ApprovalAnswering)?, center: any NotificationPosting,
        hold: @escaping @MainActor (HostRef) -> HostLinkHold? = { _ in nil },
        hostName: @escaping @MainActor (HostRef) -> String? = { _ in nil },
        clock: any Clock<Duration> = ContinuousClock(), budget: Duration = .seconds(20)
    ) {
        self.resolve = resolve
        self.center = center
        self.hold = hold
        self.hostName = hostName
        self.clock = clock
        self.budget = budget
    }

    public func respond(host: HostRef, session: SessionID, agent: AgentID, request: String, allow: Bool) async {
        guard let answerer = resolve(host) else { return }
        let decision: PermissionDecision = allow ? .allow : .deny(message: nil)
        let outcome = await answer(host: host, session: session, agent: agent, on: answerer, what: "approval answer") {
            try await answerer.respondToPending(session: session, agent: agent, requestID: request, decision: decision)
        }
        await settle(outcome, host: host, session: session, agent: agent, request: request, answerer: answerer, reply: false)
    }

    /// A Reply (#438): the text to the agent holding `request`, declining it.
    public func reply(host: HostRef, session: SessionID, agent: AgentID, request: String, text: String) async {
        guard let answerer = resolve(host) else { return }
        let outcome = await answer(host: host, session: session, agent: agent, on: answerer, what: "reply") {
            try await answerer.replyToPending(session: session, agent: agent, requestID: request, text: text)
        }
        await settle(outcome, host: host, session: session, agent: agent, request: request, answerer: answerer, reply: true)
    }

    /// A person approval's Allow Once / Deny (#482). Its notification goes once answered (or already resolved:
    /// `notFound`); any other failure keeps it.
    public func answerPerson(host: HostRef, id: String, allow: Bool) async {
        guard let answerer = resolve(host) else { return }
        let outcome = await answer(host: host, session: nil, agent: nil, on: answerer, what: "person approval answer") {
            // Sent only on a live link (a background launch is still dialling): `answer` waits once and retries.
            guard await answerer.waitUntilLoaded(timeout: .zero) else { return .notLoaded }
            do {
                try await answerer.answerPersonApproval(id, allow: allow)
            } catch let error as ProtocolError where error.code == .notFound {
                // Answered elsewhere, expired or its asker gone.
            }
            return .sent
        }
        guard outcome == .sent else { return }
        center.removeDelivered(identifiers: [PersonApprovalNotificationContent.identifier(host: host, id: id)])
    }

    /// Answers `action` (Allow / Deny, Reply, Allow Once / Deny); a tap is the app's to show: returned, nothing done.
    public func perform(_ action: NotificationAction) async -> NotificationClick? {
        switch action {
        case .open(let click): return click
        case let .respond(host, session, agent, request, allow):
            await respond(host: host, session: session, agent: agent, request: request, allow: allow)
        case let .reply(host, session, agent, request, text):
            await reply(host: host, session: session, agent: agent, request: request, text: text)
        case let .answerPerson(host, id, allow):
            await answerPerson(host: host, id: id, allow: allow)
        }
        return nil
    }

    // MARK: Answering

    /// `attempt` with the host's link held, once more after the store loads when it had no snapshot yet, all within the
    /// budget. Given up, but landed after all: the session's follow-up is removed (`session`; nil: none posted).
    private func answer(
        host: HostRef, session: SessionID?, agent: AgentID?, on answerer: any ApprovalAnswering, what: String,
        _ attempt: @escaping @MainActor () async throws -> PendingResponse
    ) async -> Outcome {
        let link = hold(host)
        let budget = budget
        let outcome = await withinBudget { () -> Outcome in
            do {
                var result = try await attempt()
                if result == .notLoaded, await answerer.waitUntilLoaded(timeout: budget) { result = try await attempt() }
                switch result {
                case .sent: return .sent
                case .stale: return .stale
                case .notLoaded: return .unreachable
                }
            } catch let error as ProtocolError {
                Self.log.error("\(what) refused: \(error)")
                return .failed
            } catch {
                // The link dropped under the request (`connectionClosed`, transport): a reach problem.
                Self.log.error("\(what) failed: \(error)")
                return .unreachable
            }
        } late: { [center] late in
            // Given up at the budget, but it landed after all: the "Couldn't reach" follow-up is wrong.
            guard late == .sent, let session else { return }
            Task { await center.removeDelivered(host: host, session: session, agent: agent) }
        } ?? .unreachable
        await link?.release()
        if outcome == .unreachable { Self.log.error("\(what) not sent: the host didn't answer in time") }
        return outcome
    }

    /// `work`'s result, or nil once `budget` runs out first: the work is then cancelled, and should it finish anyway (a
    /// request that doesn't observe the cancel) its result goes to `late`.
    private func withinBudget<T: Sendable>(
        _ work: @escaping @MainActor () async -> T, late: @escaping @MainActor (T) -> Void
    ) async -> T? {
        let race = Race<T>()
        let clock = clock
        let budget = budget
        return await withCheckedContinuation { continuation in
            race.continuation = continuation
            let worker = Task { @MainActor in
                let result = await work()
                if !race.finish(result) { late(result) }
            }
            race.timer = Task { @MainActor in
                do { try await clock.sleep(for: budget) } catch { return }
                if race.finish(nil) { worker.cancel() }
            }
        }
    }

    /// Removes the delivered notification or posts a follow-up, per `outcome`.
    private func settle(
        _ outcome: Outcome, host: HostRef, session: SessionID, agent: AgentID, request: String, answerer: any ApprovalAnswering, reply: Bool
    ) async {
        let followUp: NotificationContent.FollowUp
        switch outcome {
        case .sent, .stale:
            // A stale tap (a newer request replaced this one) must not delete the newer request's notification.
            let current = answerer.currentRequestID(session: session, agent: agent)
            guard current == nil || current == request else { return }
            await center.removeDelivered(host: host, session: session, agent: agent)
            guard outcome == .stale else { return }
            followUp = reply ? .replyNotSent : .answered
        case .unreachable: followUp = .unreachable
        case .failed: followUp = .failed
        }
        await center.post(.followUp(followUp, host: host, hostName: hostName(host), session: session, agent: agent))
    }
}

/// The first of an answer and its deadline to finish.
@MainActor
private final class Race<T: Sendable> {
    var continuation: CheckedContinuation<T?, Never>?
    var timer: Task<Void, Never>?

    /// True for the first to finish (it resumes the waiter); false once decided.
    func finish(_ value: T?) -> Bool {
        guard let continuation else { return false }
        self.continuation = nil
        timer?.cancel()
        continuation.resume(returning: value)
        return true
    }
}
