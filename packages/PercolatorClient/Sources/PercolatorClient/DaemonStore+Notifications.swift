import Foundation
import PercolatorProtocol

/// The store's host-notification subscription state (`DaemonStore.notifications`).
struct NotificationSync {
    /// The filter the person's settings and windows set.
    var filter = NotificationsSubscribeParams(kinds: [], viewing: [])
    /// Bumped by `adopt`: tells one link's subscription from the next.
    var link = 0
    /// The link generation the stream was followed on (nil = not followed).
    var followed: Int?
    /// The last filter sent on a link (accepted or refused: a refusal is not retried until the filter or the link changes).
    var sent: (link: Int, params: NotificationsSubscribeParams)?
    /// The sync in flight; each one waits for the last, so filters reach the daemon in order.
    var tail: Task<Void, Never>?
    /// Reads the followed stream; replaced by the next follow.
    var pump: Task<Void, Never>?
    /// Pushes the pump took, delivered or dropped (test seam).
    var received = 0
}

/// Host notifications (#177): the daemon decides what is news; the store subscribes with the app's filter and maps each
/// `notification` push to a `SessionNotification` from its mirror (`notificationEvents`).
extension DaemonStore {
    /// Host notifications, mapped for sessions the mirror knows. Exactly ONE long-lived consumer per store (two iterators
    /// awaiting an `AsyncStream` at once crash); spans links and `stop()`/`start()`; ends on `close()` or deinit.
    public var notificationEvents: AsyncStream<SessionNotification> { notificationStream.stream }

    /// Stores the filter (kinds the person wants, sessions a window shows) and brings the daemon in line: sent after each
    /// (re)connect's Welcome and whenever it changes. Unchanged filter → nothing sent. Empty `kinds` unsubscribes.
    public func setNotificationFilter(kinds: Set<NotificationKind>, viewing: Set<SessionID>) {
        let params = NotificationsSubscribeParams(
            kinds: NotificationKind.allCases.filter(kinds.contains), viewing: viewing.sorted { $0.description < $1.description })
        guard params != notifications.filter else { return }
        notifications.filter = params
        syncNotifications()
    }

    /// Queues one sync behind the previous: each reads the newest filter when its turn comes, so changes made while a
    /// send is unanswered coalesce into one, and an older filter never reaches the daemon after a newer one.
    func syncNotifications() {
        let previous = notifications.tail
        notifications.tail = Task { [weak self] in
            await previous?.value
            await self?.sendNotificationFilter()
        }
    }

    /// Stops the store for good (its host removed, or a replacement store took over): `stop()`, then `notificationEvents`
    /// ends, so its consumer returns. The store is not started again. A discarded store's `deinit` ends it too.
    public func close() async {
        await stop()
        notificationStream.continuation.finish()
    }

    /// Test seam: returns once every queued sync ran.
    func notificationsSettled() async {
        while let tail = notifications.tail {
            await tail.value
            if notifications.tail == tail { return }
        }
    }

    /// The current link's first non-empty filter follows (registers the stream, then subscribes); later ones update it in
    /// place. A filter already sent on this link (accepted or refused) is not sent again: a refusal (`invalidRequest`, a
    /// daemon without the service) or a lost link is logged, never retried on its own (the next change or link tries).
    private func sendNotificationFilter() async {
        guard let link else { return }
        let generation = notifications.link
        let params = notifications.filter
        if let sent = notifications.sent, sent.link == generation, sent.params == params { return }
        notifications.sent = (generation, params)
        do {
            if notifications.followed == generation {
                try await link.updateNotifications(params)
            } else {
                guard !params.kinds.isEmpty else { return }
                let stream = try await link.follow(notifications: params)
                // A newer link came up meanwhile: this stream ends with its own link, the newer one follows on its own.
                guard notifications.link == generation else { return }
                notifications.followed = generation
                pumpNotifications(stream)
            }
        } catch {
            Self.logger.debug("notifications.subscribe failed: \(error)")
        }
    }

    private func pumpNotifications(_ stream: AsyncStream<HostNotification>) {
        notifications.pump?.cancel()
        notifications.pump = Task { [weak self] in
            for await notification in stream {
                guard let self else { return }
                // The push may have overtaken the `session.upserted` that gives the agent this request (two streams, two
                // tasks): one turn lets the event loop apply what's already queued, so tool/detail are usually there.
                if awaitsMirror(notification) {
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                }
                receive(cleansNames ? RemoteNames.clean(notification) : notification)
            }
        }
    }

    /// A `waiting` approval whose agent the mirror doesn't (yet) show holding that request.
    private func awaitsMirror(_ notification: HostNotification) -> Bool {
        guard notification.kind == .waiting, let approval = notification.approval else { return false }
        let agent = sessionsByID[notification.sessionID]?.agents.first { $0.id == approval.agent }
        return agent?.pendingRequest?.requestID != approval.request
    }

    /// Checked against the filter again (a push may have been in flight when it changed) and mapped; a session the mirror
    /// doesn't know is dropped.
    private func receive(_ notification: HostNotification) {
        notifications.received += 1
        let filter = notifications.filter
        guard filter.kinds.contains(notification.kind), !filter.viewing.contains(notification.sessionID) else { return }
        guard let mapped = NotificationEvent.map(notification, sessions: sessionsByID, projects: projects) else { return }
        notificationStream.continuation.yield(mapped)
    }
}
