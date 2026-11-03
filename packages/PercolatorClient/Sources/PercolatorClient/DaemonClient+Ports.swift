import Foundation
import PercolatorProtocol

/// What `PortsSession` needs from a daemon connection. `DaemonClient` is the real one; tests script their own.
public protocol PortsSource: Sendable {
    /// `session`'s dev servers: the daemon pushes the current list right after accepting, then a full replacement on
    /// each change (an empty list too). Ends on `unsubscribe(ports:)`, a newer `follow` of the same session, or when
    /// the connection closes. A remote daemon answers only for a session the connection joined (`DaemonStore.followSession`).
    func follow(ports session: SessionID) async throws -> AsyncStream<PortsSnapshot>
    func unsubscribe(ports session: SessionID) async throws
}

extension DaemonClient: PortsSource {
    /// Each snapshot replaces the previous one, so a slow consumer needs only the newest.
    public func follow(ports session: SessionID) async throws -> AsyncStream<PortsSnapshot> {
        if isClosed { throw ClientError.connectionClosed }
        let (stream, continuation) = AsyncStream.makeStream(of: PortsSnapshot.self, bufferingPolicy: .bufferingNewest(1))
        // Registered before the request, so the initial snapshot right behind the answer isn't missed.
        portsStreams.updateValue(continuation, forKey: session)?.finish()
        do {
            try await expectAccepted(.portsSubscribe(SessionTarget(sessionID: session)))
        } catch {
            continuation.finish()
            if portsStreams[session] == continuation { portsStreams[session] = nil }
            throw error
        }
        return stream
    }

    public func unsubscribe(ports session: SessionID) async throws {
        portsStreams.removeValue(forKey: session)?.finish()
        try await expectAccepted(.portsUnsubscribe(SessionTarget(sessionID: session)))
    }

    /// Pushes for a session nobody follows are ignored.
    func deliverPorts(_ snapshot: PortsSnapshot) {
        portsStreams[snapshot.sessionID]?.yield(snapshot)
    }

    /// Connection teardown: every ports stream ends, so each `PortsSession` resubscribes on the next connection.
    func finishPortsStreams() {
        let streams = portsStreams.values
        portsStreams.removeAll()
        for continuation in streams { continuation.finish() }
    }
}
