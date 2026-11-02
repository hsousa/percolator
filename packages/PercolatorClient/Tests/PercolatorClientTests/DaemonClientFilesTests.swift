import Foundation
import Network
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct DaemonClientFilesTests {
    static let host = HostID(rawValue: "h")
    static let session = SessionID(host: host, local: "s")
    static let other = SessionID(host: host, local: "other")
    /// Its subscribe fails.
    static let refused = SessionID(host: host, local: "refused")
    /// Its subscribe pushes 40 batches before the answer (more than twice what the stream keeps).
    static let flooded = SessionID(host: host, local: "flooded")

    /// A peer answering `files.*`: subscribe `.accepted` then a push for a session nobody follows and one for the
    /// subscribed session; list/read/search fixed answers.
    private static func connect() async throws -> (DaemonClient, TerminalPeer, @Sendable () async -> Void) {
        let path = "/tmp/percolator-files-\(UUID().uuidString.prefix(6).lowercased()).sock"
        let (listener, peer) = try await TerminalPeer.start(path: path) { connection, id, request in
            switch request {
            case .filesSubscribe(let target) where target.sessionID == refused:
                try await TerminalPeer.reply(connection, id, .failure(ProtocolError(code: .invalidRequest, message: "archived")))
            case .filesSubscribe(let target) where target.sessionID == flooded:
                for index in 0 ..< 40 {
                    try await connection.send(Envelope.filesChanged(FilesChanged(sessionID: target.sessionID, dirs: ["d\(index)"])).frame())
                }
                try await TerminalPeer.reply(connection, id, .accepted)
            case .filesSubscribe(let target):
                try await TerminalPeer.reply(connection, id, .accepted)
                let stray = SessionID(host: host, local: "nobody")
                try await connection.send(Envelope.filesChanged(FilesChanged(sessionID: stray, dirs: ["x"])).frame())
                try await connection.send(Envelope.filesChanged(FilesChanged(sessionID: target.sessionID, dirs: [target.sessionID.local])).frame())
            case .filesList(let params):
                try await TerminalPeer.reply(connection, id, .fileListing(FileListing(entries: [FileEntry(name: params.path.isEmpty ? "root" : "child", kind: .file)], truncated: params.path.isEmpty ? nil : true)))
            case .filesRead:
                try await TerminalPeer.reply(connection, id, .fileContent(.binary(size: 3)))
            case .filesSearch(let params):
                try await TerminalPeer.reply(connection, id, .fileSearch(FileSearchResult(paths: [params.query], truncated: false)))
            case .filesUnsubscribe:
                try await TerminalPeer.reply(connection, id, .accepted)
            default:
                try await TerminalPeer.reply(connection, id, .failure(ProtocolError(code: .notFound, message: "no")))
            }
        }
        let (client, _) = try await DaemonClient.connect(socketPath: URL(fileURLWithPath: path), clientKind: .test)
        return (client, peer, {
            await client.close()
            listener.cancel()
            peer.cancelAll()
            try? FileManager.default.removeItem(atPath: path)
        })
    }

    @Test func followDeliversThePushRightBehindTheAnswer() async throws {
        let (client, _, cleanup) = try await Self.connect()
        let events = try await client.follow(files: Self.session)
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == FilesChanged(sessionID: Self.session, dirs: ["s"]))
        try await client.unsubscribe(files: Self.session)
        #expect(await iterator.next() == nil)
        await cleanup()
    }

    @Test func batchesGoToTheirOwnSessionOnly() async throws {
        let (client, _, cleanup) = try await Self.connect()
        let first = try await client.follow(files: Self.session)
        let second = try await client.follow(files: Self.other)
        var firstIterator = first.makeAsyncIterator()
        var secondIterator = second.makeAsyncIterator()
        #expect(await firstIterator.next() == FilesChanged(sessionID: Self.session, dirs: ["s"]))
        #expect(await secondIterator.next() == FilesChanged(sessionID: Self.other, dirs: ["other"]))
        try await client.unsubscribe(files: Self.session)
        #expect(await firstIterator.next() == nil)
        // The other session's stream is untouched by the first one's unsubscribe.
        #expect(await client.filesStreams[Self.other] != nil)
        await cleanup()
    }

    @Test func aBatchTheConsumerHadNoRoomForIsFollowedByAnOverflow() async throws {
        let (client, _, cleanup) = try await Self.connect()
        // Every push arrived before the answer, so all of them are in the stream once `follow` returns.
        let events = try await client.follow(files: Self.flooded)
        var received: [FilesChanged] = []
        for await change in events {
            received.append(change)
            if received.count == 16 { break }
        }
        // One unread overflow however many batches were dropped (it was evicted once and put back); newest batch kept.
        #expect(received.filter { $0.overflow == true }.count == 1)
        #expect(received.last == FilesChanged(sessionID: Self.flooded, dirs: ["d39"]))
        await cleanup()
    }

    @Test func aSecondFollowEndsTheFirstStream() async throws {
        let (client, _, cleanup) = try await Self.connect()
        let first = try await client.follow(files: Self.session)
        let second = try await client.follow(files: Self.session)
        var firstIterator = first.makeAsyncIterator()
        while await firstIterator.next() != nil {}
        var secondIterator = second.makeAsyncIterator()
        #expect(await secondIterator.next() == FilesChanged(sessionID: Self.session, dirs: ["s"]))
        await cleanup()
    }

    @Test func aRefusedFollowThrowsAndKeepsNoStream() async throws {
        let (client, _, cleanup) = try await Self.connect()
        await #expect(throws: ProtocolError(code: .invalidRequest, message: "archived")) {
            _ = try await client.follow(files: Self.refused)
        }
        #expect(await client.filesStreams[Self.refused] == nil)
        await cleanup()
    }

    @Test func oneShotsAnswerTheirResults() async throws {
        let (client, _, cleanup) = try await Self.connect()
        #expect(try await client.listFiles(session: Self.session, path: "") == FileListing(entries: [FileEntry(name: "root", kind: .file)]))
        #expect(try await client.listFiles(session: Self.session, path: "a") == FileListing(entries: [FileEntry(name: "child", kind: .file)], truncated: true))
        #expect(try await client.readFile(session: Self.session, path: "a") == .binary(size: 3))
        #expect(try await client.searchFiles(session: Self.session, query: "q").paths == ["q"])
        await cleanup()
    }

    @Test func closingTheConnectionEndsTheStream() async throws {
        let (client, _, cleanup) = try await Self.connect()
        let events = try await client.follow(files: Self.session)
        var iterator = events.makeAsyncIterator()
        _ = await iterator.next()
        await client.close()
        #expect(await iterator.next() == nil)
        #expect(await client.filesStreams.isEmpty)
        await cleanup()
    }

    @Test func theDaemonDroppingTheConnectionEndsEveryStream() async throws {
        let (client, peer, cleanup) = try await Self.connect()
        let first = try await client.follow(files: Self.session)
        let second = try await client.follow(files: Self.other)
        peer.cancelAll()
        for await _ in first {}
        for await _ in second {}
        #expect(await client.filesStreams.isEmpty)
        await cleanup()
    }

    @Test func aFollowOnAClosedClientThrows() async throws {
        let (client, _, cleanup) = try await Self.connect()
        await client.close()
        await #expect(throws: ClientError.connectionClosed) { _ = try await client.follow(files: Self.session) }
        #expect(await client.filesStreams.isEmpty)
        await cleanup()
    }
}
