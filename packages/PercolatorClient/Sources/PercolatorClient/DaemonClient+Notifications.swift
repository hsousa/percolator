import Foundation
import PercolatorProtocol

/// Host notifications (`notifications.subscribe`, #177): one subscription per connection, host-level (no session topic).
extension DaemonClient {
    /// Subscribes with `params` and returns the `notification` pushes. The stream is registered before the request, so a
    /// push racing the answer isn't lost; refused → nothing registered, the error thrown. A second follow ends the first
    /// stream. Ends when the connection closes. `bufferingNewest(64)`: a consumer that falls behind loses the oldest.
    public func follow(notifications params: NotificationsSubscribeParams) async throws -> AsyncStream<HostNotification> {
        if isClosed { throw ClientError.connectionClosed }
        let (stream, continuation) = AsyncStream.makeStream(of: HostNotification.self, bufferingPolicy: .bufferingNewest(64))
        let old = notificationStream
        notificationStream = continuation
        old?.finish()
        do {
            try await expectAccepted(.notificationsSubscribe(params))
        } catch {
            continuation.finish()
            if notificationStream == continuation { notificationStream = nil }
            throw error
        }
        return stream
    }

    /// Sends a new filter for the live subscription (the daemon updates it in place, no gap; empty `kinds` unsubscribes,
    /// and a later non-empty one subscribes again on the same stream). The stream stays registered either way.
    public func updateNotifications(_ params: NotificationsSubscribeParams) async throws {
        try await expectAccepted(.notificationsSubscribe(params))
    }

    /// Pushes with no follow (none yet, or refused) are dropped.
    func deliverNotification(_ notification: HostNotification) {
        notificationStream?.yield(notification)
    }

    /// Connection teardown: the stream ends, so the store follows again on the next connection.
    func finishNotificationStream() {
        let continuation = notificationStream
        notificationStream = nil
        continuation?.finish()
    }
}
