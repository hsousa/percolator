import Foundation
import PercolatorClient
import PercolatorProtocol

/// What the controller needs from the system's notification centre. `UserNotificationCenter` is the real one.
public protocol NotificationPosting: Sendable {
    /// One notification per agent per host at a time (ADR 0056): a later one about the same agent replaces the earlier (a
    /// slot notice replaces only a slot notice, a terminal's only that terminal's).
    func post(_ content: NotificationContent) async
    /// Removes `agent`'s turn notification, the session's own (one that names no agent) and its slot notice; never
    /// another agent's or a terminal's (cheap: no scan).
    func removeDelivered(host: HostRef, session: SessionID, agent: AgentID?) async
    /// Removes the delivered notifications with exactly these identifiers; fire-and-forget (no delivered-list fetch).
    func removeDelivered(identifiers: [String])
    /// Removes every delivered notification of the session, any agent's and terminal's, by scanning the delivered list
    /// (ids not tracked: the session is gone, its agents with it).
    func removeAllDelivered(host: HostRef, session: SessionID) async
    /// Removes every delivered session notification of `host` (the host was removed).
    func removeAllDelivered(host: HostRef) async
    /// One notification per pairing request; clicking it shows the pairing prompt.
    func postPairing(_ content: PairingNotificationContent) async
    func removePairing(id: String) async
    /// One notification per person approval (#492); removed by identifier (`removeDelivered(identifiers:)`).
    func postPersonApproval(_ content: PersonApprovalNotificationContent) async
    /// The system's delivered notifications, for reconciling them on connect (#438).
    func delivered() async -> [DeliveredNotification]
}

/// One delivered notification as the reconcile reads it: its identifier, string userInfo and when it was delivered.
public struct DeliveredNotification: Equatable, Sendable {
    public let identifier: String
    public let userInfo: [String: String]
    public let date: Date

    public init(identifier: String, userInfo: [String: String], date: Date) {
        self.identifier = identifier
        self.userInfo = userInfo
        self.date = date
    }
}

/// Used under UI tests and hosted unit tests: no permission prompts, nothing posted.
public struct NullNotificationCenter: NotificationPosting {
    public init() {}
    public func post(_ content: NotificationContent) async {}
    public func removeDelivered(host: HostRef, session: SessionID, agent: AgentID?) async {}
    public func removeDelivered(identifiers: [String]) {}
    public func removeAllDelivered(host: HostRef, session: SessionID) async {}
    public func removeAllDelivered(host: HostRef) async {}
    public func postPairing(_ content: PairingNotificationContent) async {}
    public func removePairing(id: String) async {}
    public func postPersonApproval(_ content: PersonApprovalNotificationContent) async {}
    public func delivered() async -> [DeliveredNotification] { [] }
}
