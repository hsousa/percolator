import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Synchronization

/// Records what a notification controller asks the system centre for.
final class FakeCenter: NotificationPosting, Sendable {
    private struct State {
        var posted: [NotificationContent] = []
        var removed: [HostSession] = []
        var removedAgents: [AgentID?] = []
        var pairings: [PairingNotificationContent] = []
        var removedPairings: [String] = []
        var removedHosts: [HostRef] = []
        var removedIdentifiers: [[String]] = []
        var scanned: [HostSession] = []
        var personApprovals: [PersonApprovalNotificationContent] = []
        var delivered: [DeliveredNotification] = []
        var deliveredFetches = 0
    }

    private let state = Mutex(State())
    var posted: [NotificationContent] { state.withLock { $0.posted } }
    var removed: [HostSession] { state.withLock { $0.removed } }
    /// Whose notification each of `removed` was.
    var removedAgents: [AgentID?] { state.withLock { $0.removedAgents } }
    var pairings: [PairingNotificationContent] { state.withLock { $0.pairings } }
    var removedPairings: [String] { state.withLock { $0.removedPairings } }
    var removedHosts: [HostRef] { state.withLock { $0.removedHosts } }
    var removedIdentifiers: [[String]] { state.withLock { $0.removedIdentifiers } }
    var personApprovals: [PersonApprovalNotificationContent] { state.withLock { $0.personApprovals } }
    /// Gone sessions whose delivered list was scanned (the fetch the read path must avoid).
    var scanned: [HostSession] { state.withLock { $0.scanned } }

    func post(_ content: NotificationContent) async { state.withLock { $0.posted.append(content) } }
    func removeDelivered(host: HostRef, session: SessionID, agent: AgentID?) async {
        state.withLock {
            $0.removed.append(HostSession(host: host, session: session))
            $0.removedAgents.append(agent)
        }
    }
    func removeDelivered(identifiers: [String]) { state.withLock { $0.removedIdentifiers.append(identifiers) } }
    func removeAllDelivered(host: HostRef, session: SessionID) async {
        state.withLock { $0.scanned.append(HostSession(host: host, session: session)) }
    }
    func removeAllDelivered(host: HostRef) async { state.withLock { $0.removedHosts.append(host) } }
    func postPairing(_ content: PairingNotificationContent) async { state.withLock { $0.pairings.append(content) } }
    func removePairing(id: String) async { state.withLock { $0.removedPairings.append(id) } }
    /// What `delivered()` answers (#438 reconcile), and how often it was asked.
    var deliveredList: [DeliveredNotification] {
        get { state.withLock { $0.delivered } }
        set { state.withLock { $0.delivered = newValue } }
    }
    var deliveredFetches: Int { state.withLock { $0.deliveredFetches } }
    func delivered() async -> [DeliveredNotification] {
        state.withLock {
            $0.deliveredFetches += 1
            return $0.delivered
        }
    }
    func postPersonApproval(_ content: PersonApprovalNotificationContent) async {
        state.withLock { $0.personApprovals.append(content) }
    }
}
