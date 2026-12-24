import Foundation
import PercolatorProtocol
@testable import PercolatorCore

/// A `NotificationSubscribing` the test drives, like `HeldPorts`: records every subscribe (with its filters), update and
/// unsubscribe; `push` yields to every live subscription whose kinds/viewing admit it (as `HostNotifier` would).
actor HeldNotifications: NotificationSubscribing {
    struct Call: Equatable {
        let kinds: Set<NotificationKind>
        let viewing: ViewedAgents
    }

    private(set) var subscribes: [Call] = []
    private(set) var handedOut: [UUID] = []
    private(set) var updates: [(id: UUID, call: Call)] = []
    private(set) var unsubscribed: [UUID] = []
    private var feeds: [UUID: (call: Call, continuation: AsyncStream<HostNotification>.Continuation)] = [:]

    /// Live (not unsubscribed) subscriptions.
    var live: Int { feeds.count }

    /// Whether every subscription handed out was given back by `unsubscribe(id)`.
    var allReleased: Bool { !handedOut.isEmpty && Set(handedOut).isSubset(of: Set(unsubscribed)) }

    func push(_ notification: HostNotification) {
        for feed in feeds.values where feed.call.kinds.contains(notification.kind) && !feed.call.viewing.covers(notification.sessionID, agent: notification.agentID) {
            feed.continuation.yield(notification)
        }
    }

    func subscribe(kinds: Set<NotificationKind>, viewing: ViewedAgents) -> NotificationSubscription {
        let call = Call(kinds: kinds, viewing: viewing)
        subscribes.append(call)
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: HostNotification.self, bufferingPolicy: .bufferingNewest(64))
        feeds[id] = (call, continuation)
        handedOut.append(id)
        return NotificationSubscription(id: id, events: stream)
    }

    func update(_ id: UUID, kinds: Set<NotificationKind>, viewing: ViewedAgents) {
        updates.append((id, Call(kinds: kinds, viewing: viewing)))
        guard let feed = feeds[id] else { return }
        feeds[id] = (Call(kinds: kinds, viewing: viewing), feed.continuation)
    }

    func unsubscribe(_ id: UUID) {
        unsubscribed.append(id)
        feeds.removeValue(forKey: id)?.continuation.finish()
    }
}
