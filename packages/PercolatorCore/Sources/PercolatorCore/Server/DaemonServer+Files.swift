import Foundation
import PercolatorProtocol

extension DaemonServer {
    /// One `files.subscribe`, the `followDiff` way: waits for the stream (or unsubscribe) it replaces, subscribes, answers
    /// `.accepted`, then pushes every `FilesChanged` until cancelled or the service ends the stream. Cancelled before it
    /// answers, it lets go of any subscription and answers with a failure. Only a failed send drops the connection.
    static func followFiles(
        _ session: SessionID, requestID: UInt64, replacing previous: Task<Void, Never>?, files: any FilesServing,
        on connection: any FrameTransport
    ) async {
        // The replaced stream must be fully done before the answer goes out, or one of its pushes could land after it.
        await previous?.value
        let superseded = ProtocolError(code: .internalError, message: "This files subscription was replaced or unsubscribed")
        guard !Task.isCancelled else {
            _ = try? await send(.failure(superseded), id: requestID, on: connection)
            return
        }
        let events: AsyncStream<FilesChanged>
        do {
            events = try await files.subscribe(session)
        } catch {
            let failure = error as? ProtocolError ?? ProtocolError(code: .internalError, message: String(describing: error))
            do { try await send(.failure(failure), id: requestID, on: connection) } catch { connection.cancel() }
            return
        }
        guard !Task.isCancelled else {
            // Iterating in a cancelled task ends the stream at once, which drops this subscriber from the service.
            for await _ in events {}
            _ = try? await send(.failure(superseded), id: requestID, on: connection)
            return
        }
        do {
            guard try await send(.accepted, id: requestID, on: connection) else { return }
            for await change in events {
                try await connection.send(Envelope.filesChanged(change).frame())
            }
        } catch {
            // Cancellation (replaced, unsubscribed, teardown) is not a transport failure.
            if !Task.isCancelled { connection.cancel() }
        }
    }
}
