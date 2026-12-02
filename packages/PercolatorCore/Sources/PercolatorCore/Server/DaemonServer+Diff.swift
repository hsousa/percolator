import Foundation
import PercolatorProtocol

/// A connection's diff stream: one per session and scope (#1154).
struct DiffStreamKey: Hashable {
    let session: SessionID
    let scope: DiffScope

    init(_ session: SessionID, _ scope: DiffScope) {
        self.session = session
        self.scope = scope
    }
}

/// `diff.subscribe` streaming of `DaemonServer`.
extension DaemonServer {
    /// One `diff.subscribe`: waits for the stream (or unsubscribe) it replaces, subscribes (off the read loop: the first
    /// summary runs git), answers with the summary, then pushes every later summary until cancelled or the service ends
    /// the stream. A diff stream never costs the connection: the wait has no timeout (git ignores cancellation, so a
    /// replaced stream can take as long as its git run), and only a failed send drops the connection.
    /// Cancelled (replaced, unsubscribed) before it answers, it lets go of any subscription and answers with a failure, so
    /// the client's request isn't left waiting and no summary of a stream nobody follows goes out.
    static func followDiff(
        _ key: DiffStreamKey, requestID: UInt64, replacing previous: Task<Void, Never>?, diffs: any DiffSubscribing,
        on connection: any FrameTransport
    ) async {
        // The replaced stream must be fully done before the answer goes out, or one of its pushes could land after it.
        await previous?.value
        let superseded = ProtocolError(code: .internalError, message: "This diff subscription was replaced or unsubscribed")
        guard !Task.isCancelled else {
            _ = try? await send(.failure(superseded), id: requestID, on: connection)
            return
        }
        let subscription: (summary: DiffSummary, events: AsyncStream<DiffSummary>)
        do {
            subscription = try await diffs.subscribe(key.session, scope: key.scope)
        } catch {
            let failure = error as? ProtocolError ?? ProtocolError(code: .internalError, message: String(describing: error))
            do { try await send(.failure(failure), id: requestID, on: connection) } catch { connection.cancel() }
            return
        }
        guard !Task.isCancelled else {
            // Iterating in a cancelled task ends the stream at once, which drops this subscriber from the service.
            for await _ in subscription.events {}
            _ = try? await send(.failure(superseded), id: requestID, on: connection)
            return
        }
        do {
            guard try await send(.diffSummary(subscription.summary), id: requestID, on: connection) else { return }
            for await summary in subscription.events {
                try await connection.send(diffFrame(summary))
            }
        } catch {
            // Cancellation (replaced, unsubscribed, teardown) is not a transport failure.
            if !Task.isCancelled { connection.cancel() }
        }
    }

    /// A pushed summary as a frame; one too big for a frame is cut to its first files and marked truncated.
    static func diffFrame(_ summary: DiffSummary) throws -> Frame {
        var summary = summary
        var frame = try Envelope.diff(summary).frame()
        while !FrameCodec.fits(frame), summary.files.count > 1 {
            summary.files = Array(summary.files.prefix(summary.files.count / 2))
            summary.truncated = true
            frame = try Envelope.diff(summary).frame()
        }
        return frame
    }
}
