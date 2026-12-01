import os
import PercolatorClient
import PercolatorProtocol

/// Something that answers a pending request (`DaemonStore`); a seam for tests.
@MainActor
public protocol ApprovalAnswering {
    func respondToPending(session: SessionID, requestID: String, decision: PermissionDecision) async throws -> PendingResponse
    /// The id of the session's current pending request (`Session.firstPendingRequest`, any kind), nil when none.
    func currentRequestID(session: SessionID) -> String?
    /// A Reply's text to the agent holding `requestID`, declining it (`DaemonStore.replyToPending`, #438).
    func replyToPending(session: SessionID, requestID: String, text: String) async throws -> PendingResponse
    /// A person approval's answer (#482).
    func answerPersonApproval(_ id: String, allow: Bool) async throws
    /// Waits up to `timeout` for the store to have a snapshot; true once it has.
    func waitUntilLoaded(timeout: Duration) async -> Bool
}

extension DaemonStore: ApprovalAnswering {
    public func waitUntilLoaded(timeout: Duration) async -> Bool { await waitUntilConnected(timeout: timeout) }
}

/// Answers an approval from a notification's Allow / Deny on the right host's store, then removes the delivered
/// notification unless a newer request is pending now. An unknown host does nothing; a failed answer is logged and
/// keeps the notification (the session still waits). A store with no snapshot yet (the app launched in the background
/// for the action, or the host is reconnecting) is waited for up to `loadTimeout`, then asked once more; still not
/// loaded → the notification stays. A request already answered elsewhere is `.stale` (`respondToPending`): done.
@MainActor
public struct ApprovalResponder {
    public let resolve: @MainActor (HostRef) -> (any ApprovalAnswering)?
    public let center: any NotificationPosting
    public let loadTimeout: Duration
    private static let log = Logger(subsystem: "com.butitworks.percolator", category: "notifications")

    public init(
        resolve: @escaping @MainActor (HostRef) -> (any ApprovalAnswering)?, center: any NotificationPosting,
        loadTimeout: Duration = .seconds(5)
    ) {
        self.resolve = resolve
        self.center = center
        self.loadTimeout = loadTimeout
    }

    public func respond(host: HostRef, session: SessionID, request: String, allow: Bool) async {
        guard let answerer = resolve(host) else { return }
        let decision: PermissionDecision = allow ? .allow : .deny(message: nil)
        do {
            var result = try await answerer.respondToPending(session: session, requestID: request, decision: decision)
            if result == .notLoaded, await answerer.waitUntilLoaded(timeout: loadTimeout) {
                result = try await answerer.respondToPending(session: session, requestID: request, decision: decision)
            }
            guard result != .notLoaded else {
                Self.log.error("approval answer not sent: the host's state did not load in time")
                return
            }
        } catch {
            Self.log.error("approval answer failed: \(error)")
            return
        }
        // A stale tap (a newer request replaced this one) must not delete the newer request's notification.
        let current = answerer.currentRequestID(session: session)
        guard current == nil || current == request else { return }
        await center.removeDelivered(host: host, session: session)
    }

    /// A Reply (#438): the text to the agent holding `request`, declining it. Sent once the store has a snapshot (waited
    /// for as an answer is); a request answered elsewhere sends nothing (logged: the text is lost, #1130 adds a follow-up
    /// notice). The notification goes unless a newer request is pending now.
    public func reply(host: HostRef, session: SessionID, request: String, text: String) async {
        guard let answerer = resolve(host) else { return }
        do {
            var result = try await answerer.replyToPending(session: session, requestID: request, text: text)
            if result == .notLoaded, await answerer.waitUntilLoaded(timeout: loadTimeout) {
                result = try await answerer.replyToPending(session: session, requestID: request, text: text)
            }
            switch result {
            case .notLoaded:
                Self.log.error("reply not sent: the host's state did not load in time")
                return
            case .stale: Self.log.notice("reply not sent: the request was answered elsewhere")
            case .sent: break
            }
        } catch {
            Self.log.error("reply failed: \(error)")
            return
        }
        let current = answerer.currentRequestID(session: session)
        guard current == nil || current == request else { return }
        await center.removeDelivered(host: host, session: session)
    }

    /// A person approval's Allow Once / Deny (#482). Its notification goes once answered (or already resolved:
    /// `notFound`); any other failure keeps it.
    public func answerPerson(host: HostRef, id: String, allow: Bool) async {
        guard let answerer = resolve(host) else { return }
        do {
            try await answerer.answerPersonApproval(id, allow: allow)
        } catch let error as ProtocolError where error.code == .notFound {
            // Answered elsewhere, expired or its asker gone.
        } catch {
            Self.log.error("person approval answer failed: \(error)")
            return
        }
        center.removeDelivered(identifiers: [PersonApprovalNotificationContent.identifier(host: host, id: id)])
    }

    /// Answers `action` (Allow / Deny, Reply, Allow Once / Deny); a tap is the app's to show: returned, nothing done.
    public func perform(_ action: NotificationAction) async -> NotificationClick? {
        switch action {
        case .open(let click): return click
        case let .respond(host, session, _, request, allow):
            await respond(host: host, session: session, request: request, allow: allow)
        case let .reply(host, session, _, request, text):
            await reply(host: host, session: session, request: request, text: text)
        case let .answerPerson(host, id, allow):
            await answerPerson(host: host, id: id, allow: allow)
        }
        return nil
    }
}
