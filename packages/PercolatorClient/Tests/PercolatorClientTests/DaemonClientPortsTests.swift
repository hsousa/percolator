import Foundation
import Network
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct DaemonClientPortsTests {
    static let host = HostID(rawValue: "h")
    static let session = SessionID(host: host, local: "s")
    static let other = SessionID(host: host, local: "other")
    /// Its subscribe fails.
    static let refused = SessionID(host: host, local: "refused")
    /// Its subscribe pushes a snapshot before the answer.
    static let early = SessionID(host: host, local: "early")

    /// Its subscribe pushes an empty snapshot.
    static let empty = SessionID(host: host, local: "empty")
    /// Its subscribe pushes three snapshots in a row.
    static let burst = SessionID(host: host, local: "burst")

    private static func snapshot(_ session: SessionID, _ port: Int) -> PortsSnapshot {
        PortsSnapshot(sessionID: session, servers: [PortsSessionTests.server(port)])
    }

    /// A peer answering `ports.*`: subscribe `.accepted` then a push for a session nobody follows and the initial
    /// snapshot for the subscribed one.
    private static func connect() async throws -> (DaemonClient, @Sendable () async -> Void) {
        let path = "/tmp/percolator-ports-\(UUID().uuidString.prefix(6).lowercased()).sock"
        let (listener, peer) = try await TerminalPeer.start(path: path) { connection, id, request in
            switch request {
            case .portsSubscribe(let target) where target.sessionID == refused:
                try await TerminalPeer.reply(connection, id, .failure(ProtocolError(code: .invalidRequest, message: "archived")))
            case .portsSubscribe(let target) where target.sessionID == early:
                try await connection.send(Envelope.ports(snapshot(target.sessionID, 1111)).frame())
                try await TerminalPeer.reply(connection, id, .accepted)
            case .portsSubscribe(let target) where target.sessionID == empty:
                try await TerminalPeer.reply(connection, id, .accepted)
                try await connection.send(Envelope.ports(PortsSnapshot(sessionID: empty, servers: [])).frame())
            case .portsSubscribe(let target) where target.sessionID == burst:
                try await TerminalPeer.reply(connection, id, .accepted)
                for port in [1000, 2000, 3000] { try await connection.send(Envelope.ports(snapshot(burst, port)).frame()) }
            case .portsSubscribe(let target):
                try await TerminalPeer.reply(connection, id, .accepted)
                try await connection.send(Envelope.ports(snapshot(SessionID(host: host, local: "nobody"), 1)).frame())
                try await connection.send(Envelope.ports(snapshot(target.sessionID, 3000)).frame())
            case .portsUnsubscribe:
                try await TerminalPeer.reply(connection, id, .accepted)
            default:
                try await TerminalPeer.reply(connection, id, .failure(ProtocolError(code: .notFound, message: "no")))
            }
        }
        let (client, _) = try await DaemonClient.connect(socketPath: URL(fileURLWithPath: path), clientKind: .test)
        return (client, {
            await client.close()
            listener.cancel()
            peer.cancelAll()
            try? FileManager.default.removeItem(atPath: path)
        })
    }

    @Test func followDeliversTheInitialSnapshotAndIgnoresUnfollowedSessions() async throws {
        let (client, cleanup) = try await Self.connect()
        let events = try await client.follow(ports: Self.session)
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == Self.snapshot(Self.session, 3000))
        try await client.unsubscribe(ports: Self.session)
        #expect(await iterator.next() == nil)
        await cleanup()
    }

    @Test func aPushBeforeTheAnswerIsKept() async throws {
        let (client, cleanup) = try await Self.connect()
        let events = try await client.follow(ports: Self.early)
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == Self.snapshot(Self.early, 1111))
        await cleanup()
    }

    @Test func snapshotsGoToTheirOwnSessionOnly() async throws {
        let (client, cleanup) = try await Self.connect()
        let first = try await client.follow(ports: Self.session)
        let second = try await client.follow(ports: Self.other)
        var firstIterator = first.makeAsyncIterator()
        var secondIterator = second.makeAsyncIterator()
        #expect(await firstIterator.next() == Self.snapshot(Self.session, 3000))
        #expect(await secondIterator.next() == Self.snapshot(Self.other, 3000))
        await cleanup()
    }

    @Test func aRefusedFollowThrowsAndKeepsNoStream() async throws {
        let (client, cleanup) = try await Self.connect()
        await #expect(throws: ProtocolError(code: .invalidRequest, message: "archived")) {
            _ = try await client.follow(ports: Self.refused)
        }
        #expect(await client.portsStreams[Self.refused] == nil)
        await cleanup()
    }

    @Test func closingTheConnectionEndsTheStream() async throws {
        let (client, cleanup) = try await Self.connect()
        let events = try await client.follow(ports: Self.session)
        var iterator = events.makeAsyncIterator()
        _ = await iterator.next()
        await client.close()
        #expect(await iterator.next() == nil)
        #expect(await client.portsStreams.isEmpty)
        await cleanup()
    }

    @Test func aSecondFollowEndsTheFirstStream() async throws {
        let (client, cleanup) = try await Self.connect()
        let first = try await client.follow(ports: Self.session)
        let second = try await client.follow(ports: Self.session)
        var firstIterator = first.makeAsyncIterator()
        while await firstIterator.next() != nil {}
        var secondIterator = second.makeAsyncIterator()
        #expect(await secondIterator.next() == Self.snapshot(Self.session, 3000))
        await cleanup()
    }

    @Test func anEmptySnapshotIsDelivered() async throws {
        let (client, cleanup) = try await Self.connect()
        let events = try await client.follow(ports: Self.empty)
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == PortsSnapshot(sessionID: Self.empty, servers: []))
        await cleanup()
    }

    @Test func pushesWithNoReaderCoalesceToTheNewest() async throws {
        let (client, cleanup) = try await Self.connect()
        let burst = try await client.follow(ports: Self.burst)
        // The peer handles requests in order: once this answer's snapshot is in, the burst's three were routed.
        let marker = try await client.follow(ports: Self.session)
        var markerIterator = marker.makeAsyncIterator()
        _ = await markerIterator.next()
        try await client.unsubscribe(ports: Self.burst)
        var iterator = burst.makeAsyncIterator()
        #expect(await iterator.next() == Self.snapshot(Self.burst, 3000))
        #expect(await iterator.next() == nil)
        await cleanup()
    }
}
