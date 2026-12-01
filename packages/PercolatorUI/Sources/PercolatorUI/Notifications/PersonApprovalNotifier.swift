import Foundation
import PercolatorClient
import PercolatorProtocol

/// A person approval waiting on a host (#492, ADR 0005): client-posted from the store's pending list, never a daemon
/// `HostNotification` (it has no session). No actions: answering takes the armed sheet; a click shows the host.
public struct PersonApprovalNotificationContent: Equatable, Sendable {
    public let host: HostRef
    public let id: String
    public let title: String
    /// The host's name for a remote host; empty for This Mac.
    public let subtitle: String
    public let body: String

    public init(host: HostRef, id: String, title: String, subtitle: String, body: String) {
        self.host = host
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.body = body
    }

    /// `<host>|person|<id>`: host-qualified (removing a host removes it, `NotificationContent.isIdentifier(_:of:)`) and
    /// never a session's form (a session id always holds a `:`).
    public var identifier: String { Self.identifier(host: host, id: id) }

    public static func identifier(host: HostRef, id: String) -> String { "\(host.rawValue)|person|\(id)" }

    /// What a click (or Allow Once / Deny) hands back (`NotificationClick.personApproval`), marked live (#438).
    public var userInfo: [String: String] {
        [
            NotificationClick.personApprovalKey: id, NotificationClick.hostKey: host.rawValue,
            NotificationContent.liveKey: NotificationReconcile.Live.person.rawValue,
        ]
    }

    /// Allow Once / Deny (#438); a client that answers only in its armed sheet (the Mac) posts without it.
    public var categoryIdentifier: String { NotificationAction.personCategory }

    public static func make(from request: PersonApprovalRequest, host: HostRef, hostName: String?) -> PersonApprovalNotificationContent {
        PersonApprovalNotificationContent(
            host: host, id: request.id,
            title: String(localized: "Approval needed: \(request.summary)", bundle: #bundle),
            subtitle: hostName ?? "",
            body: String(localized: "Asked \(request.origin)\(request.provenance ?? ""). Open Percolator to answer.", bundle: #bundle)
        )
    }
}

/// What a window reports for person approvals: whether it is the key window of the active app, which host it shows,
/// whether it can present a sheet now, and the request it presents.
public struct PersonApprovalWindow: Equatable, Sendable {
    public var host: HostRef
    public var active: Bool
    public var eligible: Bool
    public var presenting: String?

    public init(host: HostRef, active: Bool, eligible: Bool, presenting: String? = nil) {
        self.host = host
        self.active = active
        self.eligible = eligible
        self.presenting = presenting
    }
}

/// When a person approval needs a notification. Pure.
public enum PersonApprovalNotices {
    /// The hosts whose pending approvals the person sees now or next: the app is active and its active window shows the
    /// host and either can present a sheet or already presents one of that host's requests (`PersonApprovalPresentation`
    /// then shows them oldest first). Every other host's pending approvals need a notification.
    public static func visibleHosts(
        windows: some Collection<PersonApprovalWindow>, appActive: Bool, pending: [HostRef: [PersonApprovalRequest]]
    ) -> Set<HostRef> {
        guard appActive else { return [] }
        var hosts: Set<HostRef> = []
        for window in windows where window.active {
            let requests = pending[window.host] ?? []
            if window.eligible || requests.contains(where: { $0.id == window.presenting }) { hosts.insert(window.host) }
        }
        return hosts
    }
}

/// Posts a notification for each person approval the person can't see (`PersonApprovalNotices`), once per request while
/// it stays pending, and removes it once the request is no longer listed (answered, expired, asker gone, host removed or
/// disconnected: a reconnect's replay posts it again) or its host becomes visible (the sheet is up or next).
@MainActor
public final class PersonApprovalNotifier {
    private struct Key: Hashable {
        let host: HostRef
        let id: String
    }

    private var center: any NotificationPosting
    /// The pending requests posted: each is news once while it stays pending (hidden again after its host was visible,
    /// it isn't re-posted).
    private var posted: Set<Key> = []
    private var delivered: Set<Key> = []

    public init(center: any NotificationPosting = NullNotificationCenter()) {
        self.center = center
    }

    /// Swaps in the real centre once the app can handle its clicks.
    public func useCenter(_ center: any NotificationPosting) { self.center = center }

    /// - Parameters:
    ///   - pending: each host's pending person approvals (a host absent: none).
    ///   - hostNames: remote hosts' names (This Mac has none).
    ///   - visible: `PersonApprovalNotices.visibleHosts`.
    public func update(pending: [HostRef: [PersonApprovalRequest]], hostNames: [HostRef: String], visible: Set<HostRef>) async {
        let current = Set(pending.flatMap { host, requests in requests.map { Key(host: host, id: $0.id) } })
        // A request no longer listed is answered, expired or its host is away: one that comes back (a reconnect's
        // replay) is news again. Also keeps `posted` bounded by what is pending.
        posted.formIntersection(current)
        let gone = delivered.filter { !current.contains($0) || visible.contains($0.host) }
        if !gone.isEmpty {
            delivered.subtract(gone)
            center.removeDelivered(identifiers: gone.map { PersonApprovalNotificationContent.identifier(host: $0.host, id: $0.id) }.sorted())
        }
        for (host, requests) in pending.sorted(by: { $0.key.rawValue < $1.key.rawValue }) where !visible.contains(host) {
            for request in requests where posted.insert(Key(host: host, id: request.id)).inserted {
                delivered.insert(Key(host: host, id: request.id))
                await center.postPersonApproval(.make(from: request, host: host, hostName: hostNames[host]))
            }
        }
    }
}
