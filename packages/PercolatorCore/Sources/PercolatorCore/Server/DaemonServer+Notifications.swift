import Foundation
import PercolatorProtocol
import Synchronization

/// A connection's `notifications.subscribe` state (#177): its live subscription and the task pushing it, plus the chain
/// every request on it runs through in arrival order (a subscribe still starting is finished before the next is applied).
/// Teardown (`cancel()`) stops the chain and the pump; a pump started after it is stopped at once.
final class NotificationsFollow: Sendable {
    private struct State {
        var chain: Task<Void, Never>?
        var pump: Task<Void, Never>?
        var subscription: UUID?
        var cancelled = false
    }

    private let state = Mutex(State())

    var isCancelled: Bool { state.withLock { $0.cancelled } }

    /// The live subscription, if its pump has not ended.
    var subscription: UUID? { state.withLock { $0.subscription } }

    /// Runs `operation` after every request enqueued before it.
    func enqueue(_ operation: @escaping @Sendable () async -> Void) {
        state.withLock { state in
            let previous = state.chain
            let task = Task {
                await previous?.value
                await operation()
            }
            if state.cancelled { task.cancel() }
            state.chain = task
        }
    }

    /// Starts and records `subscription`'s pump in one step (so its `ended` can't come first); cancelled at once when the
    /// connection is already torn down.
    func start(_ subscription: UUID, pump: @escaping @Sendable () async -> Void) {
        state.withLock { state in
            let task = Task { await pump() }
            guard !state.cancelled else { task.cancel(); return }
            state.pump = task
            state.subscription = subscription
        }
    }

    /// Forgets `subscription` (its pump is ending); a later subscribe starts a fresh one.
    func ended(_ subscription: UUID) {
        state.withLock { state in
            guard state.subscription == subscription else { return }
            state.subscription = nil
            state.pump = nil
        }
    }

    /// Takes the pump away (for an unsubscribe) so nothing updates it any more.
    func takePump() -> Task<Void, Never>? {
        state.withLock { state in
            defer { state.pump = nil; state.subscription = nil }
            return state.pump
        }
    }

    func cancel() {
        state.withLock { state in
            state.cancelled = true
            state.chain?.cancel()
            state.pump?.cancel()
        }
    }
}

extension DaemonServer {
    /// `notifications.subscribe` in the connection loop (#177): host-level, so a remote connection needs no topic. Without
    /// a notifier it is refused. Otherwise it is applied in order on `follow`: the first subscribe starts a stream, a
    /// repeat updates its filters in place (no restart: nothing in flight is lost), empty `kinds` end it.
    static func subscribeNotifications(
        _ params: NotificationsSubscribeParams, requestID: UInt64, follow: NotificationsFollow,
        notifications: (any NotificationSubscribing)?, on connection: any FrameTransport
    ) async throws {
        guard let notifications else {
            let failure = ProtocolError(code: .invalidRequest, message: "Notifications aren't available")
            _ = try await send(.failure(failure), id: requestID, on: connection)
            return
        }
        follow.enqueue {
            await applyNotifications(params, requestID: requestID, follow: follow, notifications: notifications, on: connection)
        }
    }

    /// One `notifications.subscribe`, after every earlier one on the connection. Empty `kinds`: cancels and awaits the
    /// stream (given back), then answers. A live stream: `update` on it, then answers, so later pushes honour the new
    /// filter. None: subscribes, answers `.accepted`, then pushes each `notification` envelope (`followNotifications`).
    /// Torn down before it answers, it answers with a failure; every subscription it makes is given back however it ends.
    static func applyNotifications(
        _ params: NotificationsSubscribeParams, requestID: UInt64, follow: NotificationsFollow,
        notifications: any NotificationSubscribing, on connection: any FrameTransport
    ) async {
        let superseded = ProtocolError(code: .internalError, message: "This notifications subscription was replaced or unsubscribed")
        guard !params.kinds.isEmpty else {
            // Answered once the stream is done, so no push follows the answer.
            let pump = follow.takePump()
            pump?.cancel()
            await pump?.value
            _ = try? await send(.accepted, id: requestID, on: connection)
            return
        }
        guard !follow.isCancelled else {
            _ = try? await send(.failure(superseded), id: requestID, on: connection)
            return
        }
        let kinds = Set(params.kinds), viewing = Set(params.viewing)
        if let live = follow.subscription {
            await notifications.update(live, kinds: kinds, viewing: viewing)
            _ = try? await send(.accepted, id: requestID, on: connection)
            return
        }
        let subscription = await notifications.subscribe(kinds: kinds, viewing: viewing)
        guard !follow.isCancelled else {
            await notifications.unsubscribe(subscription.id)
            _ = try? await send(.failure(superseded), id: requestID, on: connection)
            return
        }
        // Answered before the pump starts, so no push precedes the answer.
        let answered: Bool
        do {
            answered = try await send(.accepted, id: requestID, on: connection)
        } catch {
            if !follow.isCancelled { connection.cancel() }
            answered = false
        }
        guard answered else {
            await notifications.unsubscribe(subscription.id)
            return
        }
        follow.start(subscription.id) {
            await followNotifications(subscription, follow: follow, notifications: notifications, on: connection)
        }
    }

    /// Pushes each `notification` envelope of `subscription` until cancelled (unsubscribe, teardown) or the notifier ends
    /// the stream, then gives the subscription back (`unsubscribe(id)`). Only a failed send drops the connection.
    static func followNotifications(
        _ subscription: NotificationSubscription, follow: NotificationsFollow,
        notifications: any NotificationSubscribing, on connection: any FrameTransport
    ) async {
        do {
            for await notification in subscription.events {
                try await connection.send(Envelope.notification(notification).frame())
            }
        } catch {
            // Cancellation (unsubscribed, teardown) is not a transport failure.
            if !Task.isCancelled { connection.cancel() }
        }
        follow.ended(subscription.id)
        await notifications.unsubscribe(subscription.id)
    }
}
