import Foundation
import Network
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct DaemonClientNotificationsTests {
    static let host = HostID(rawValue: "h")
    static let session = SessionID(host: host, local: "s")

    static func note(_ id: String, _ kind: NotificationKind = .finished) -> HostNotification {
        HostNotification(id: id, sessionID: session, kind: kind)
    }

    /// A peer answering `notifications.subscribe` by its kinds: `[.stopped]` is refused (`invalidRequest`); `[.waiting]`
    /// pushes `early` before `.accepted`; `[.finished]` answers then pushes `after-<n>` (n = subscribes so far); `[]` just
    /// answers. `ports.unsubscribe` pushes `stray` (nobody follows yet) before answering.
    private static func connect() async throws -> (DaemonClient, @Sendable () async -> Void) {
        let path = "/tmp/percolator-notes-\(UUID().uuidString.prefix(6).lowercased()).sock"
        let count = NoteCounter()
        let (listener, peer) = try await TerminalPeer.start(path: path) { connection, id, request in
            switch request {
            case .notificationsSubscribe(let params) where params.kinds == [.stopped]:
                try await TerminalPeer.reply(connection, id, .failure(ProtocolError(code: .invalidRequest, message: "no service")))
            case .notificationsSubscribe(let params) where params.kinds == [.waiting]:
                try await connection.send(Envelope.notification(note("early", .waiting)).frame())
                try await TerminalPeer.reply(connection, id, .accepted)
            case .notificationsSubscribe(let params) where params.kinds == [.finished]:
                let n = count.next()
                try await TerminalPeer.reply(connection, id, .accepted)
                try await connection.send(Envelope.notification(note("after-\(n)")).frame())
            case .notificationsSubscribe:
                try await TerminalPeer.reply(connection, id, .accepted)
            case .portsUnsubscribe:
                try await connection.send(Envelope.notification(note("stray")).frame())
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

    @Test func aPushBeforeTheAnswerIsKept() async throws {
        let (client, cleanup) = try await Self.connect()
        let stream = try await client.follow(notifications: NotificationsSubscribeParams(kinds: [.waiting]))
        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next() == Self.note("early", .waiting))
        await cleanup()
    }

    @Test func pushesBeforeAnyFollowAreDropped() async throws {
        let (client, cleanup) = try await Self.connect()
        try await client.unsubscribe(ports: Self.session) // the peer pushes `stray` before answering
        let stream = try await client.follow(notifications: NotificationsSubscribeParams(kinds: [.finished]))
        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next() == Self.note("after-1"))
        await cleanup()
    }

    @Test func aRefusedFollowThrowsAndRegistersNothing() async throws {
        let (client, cleanup) = try await Self.connect()
        await #expect(throws: ProtocolError.self) {
            _ = try await client.follow(notifications: NotificationsSubscribeParams(kinds: [.stopped]))
        }
        #expect(await client.notificationStream == nil)
        await cleanup()
    }

    @Test func anUpdateKeepsTheStream() async throws {
        let (client, cleanup) = try await Self.connect()
        let stream = try await client.follow(notifications: NotificationsSubscribeParams(kinds: [.finished]))
        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next() == Self.note("after-1"))
        try await client.updateNotifications(NotificationsSubscribeParams(kinds: [.finished], viewing: [Self.session]))
        // `[.finished]` with viewing doesn't match the scripted case: plain accept. Then a real update pushes after-2.
        try await client.updateNotifications(NotificationsSubscribeParams(kinds: [.finished]))
        #expect(await iterator.next() == Self.note("after-2"))
        await cleanup()
    }

    @Test func aRefusedUpdateThrowsAndKeepsTheStream() async throws {
        let (client, cleanup) = try await Self.connect()
        _ = try await client.follow(notifications: NotificationsSubscribeParams(kinds: [.finished]))
        await #expect(throws: ProtocolError.self) {
            try await client.updateNotifications(NotificationsSubscribeParams(kinds: [.stopped]))
        }
        #expect(await client.notificationStream != nil)
        await cleanup()
    }

    @Test func aSecondFollowEndsTheFirst() async throws {
        let (client, cleanup) = try await Self.connect()
        let first = try await client.follow(notifications: NotificationsSubscribeParams(kinds: [.finished]))
        let second = try await client.follow(notifications: NotificationsSubscribeParams(kinds: [.finished]))
        var drained: [HostNotification] = []
        for await note in first { drained.append(note) }
        // The first stream ended; anything it got came before the second follow registered.
        #expect(!drained.contains(Self.note("after-2")))
        // `after-1` may reach the second stream (pushed behind the first answer, read once the second registered).
        var iterator = second.makeAsyncIterator()
        var next = await iterator.next()
        if next == Self.note("after-1") { next = await iterator.next() }
        #expect(next == Self.note("after-2"))
        await cleanup()
    }

    @Test func teardownFinishesTheStream() async throws {
        let (client, cleanup) = try await Self.connect()
        let stream = try await client.follow(notifications: NotificationsSubscribeParams(kinds: [.finished]))
        await client.close()
        var received: [HostNotification] = []
        for await note in stream { received.append(note) }
        #expect(received.count <= 1)
        #expect(await client.notificationStream == nil)
        await cleanup()
    }

    @Test func followAfterCloseThrows() async throws {
        let (client, cleanup) = try await Self.connect()
        await client.close()
        await #expect(throws: ClientError.self) {
            _ = try await client.follow(notifications: NotificationsSubscribeParams(kinds: [.finished]))
        }
        await cleanup()
    }
}

/// A thread-safe counter for scripted peers.
private final class NoteCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func next() -> Int {
        lock.withLock {
            value += 1
            return value
        }
    }
}
