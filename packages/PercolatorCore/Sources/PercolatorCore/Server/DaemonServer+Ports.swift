import Foundation
import PercolatorProtocol

extension DaemonServer {
    /// One `ports.subscribe` (#257), the `followFiles` way: waits for the stream (or unsubscribe) it replaces, subscribes,
    /// answers `.accepted`, pushes the session's current servers as a `ports` envelope, then every change until cancelled or
    /// the service ends the stream. Cancelled before it answers, it answers with a failure. However it ends, it gives the
    /// subscription back (`unsubscribe(id)`), so the last one leaving stops the polling. Only a failed send drops the connection.
    static func followPorts(
        _ session: SessionID, requestID: UInt64, replacing previous: Task<Void, Never>?, ports: any PortSubscribing,
        on connection: any FrameTransport
    ) async {
        // The replaced stream must be fully done before the answer goes out, or one of its pushes could land after it.
        await previous?.value
        let superseded = ProtocolError(code: .internalError, message: "This ports subscription was replaced or unsubscribed")
        guard !Task.isCancelled else {
            _ = try? await send(.failure(superseded), id: requestID, on: connection)
            return
        }
        let subscription = await ports.subscribe(session)
        guard !Task.isCancelled else {
            await ports.unsubscribe(subscription.id)
            _ = try? await send(.failure(superseded), id: requestID, on: connection)
            return
        }
        do {
            if try await send(.accepted, id: requestID, on: connection) {
                try await connection.send(Envelope.ports(subscription.snapshot).frame())
                for await snapshot in subscription.events {
                    try await connection.send(Envelope.ports(snapshot).frame())
                }
            }
        } catch {
            // Cancellation (replaced, unsubscribed, teardown) is not a transport failure.
            if !Task.isCancelled { connection.cancel() }
        }
        await ports.unsubscribe(subscription.id)
    }
}
