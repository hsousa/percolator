import Foundation
import Network
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct DaemonClientFilePreviewTests {
    static let host = HostID(rawValue: "h")
    static let session = SessionID(host: host, local: "s")

    /// A peer answering `files.watch` `.accepted` then a push for another path and one for the watched path; `refused.md`
    /// is refused; `files.readRange` echoes the offset as one byte.
    private static func connect() async throws -> (DaemonClient, @Sendable () async -> Void) {
        let path = "/tmp/percolator-fp-\(UUID().uuidString.prefix(6).lowercased()).sock"
        let (listener, peer) = try await TerminalPeer.start(path: path) { connection, id, request in
            switch request {
            case .filesWatch(let params) where params.path == "refused.md":
                try await TerminalPeer.reply(connection, id, .failure(ProtocolError(code: .invalidRequest, message: "Too many")))
            case .filesWatch(let params):
                try await TerminalPeer.reply(connection, id, .accepted)
                try await connection.send(Envelope.fileChanged(FileChanged(sessionID: params.sessionID, path: "other.md", change: .deleted)).frame())
                try await connection.send(Envelope.fileChanged(FileChanged(sessionID: params.sessionID, path: params.path, change: .modified)).frame())
            case .filesUnwatch:
                try await TerminalPeer.reply(connection, id, .accepted)
            case .filesReadRange(let params):
                try await TerminalPeer.reply(connection, id, .fileChunk(FileChunk(data: Data([UInt8(params.offset)]), total: 9, version: "v")))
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

    @Test func followDeliversOnlyItsOwnPathAndUnwatchEndsIt() async throws {
        let (client, cleanup) = try await Self.connect()
        let changes = try await client.follow(file: "a.md", in: Self.session)
        var iterator = changes.makeAsyncIterator()
        #expect(await iterator.next() == .modified)
        try await client.unwatch(file: "a.md", in: Self.session)
        #expect(await iterator.next() == nil)
        await cleanup()
    }

    @Test func aRefusedWatchDropsItsStream() async throws {
        let (client, cleanup) = try await Self.connect()
        await #expect(throws: ProtocolError.self) { _ = try await client.follow(file: "refused.md", in: Self.session) }
        #expect(await client.fileWatchStreams.isEmpty)
        await cleanup()
    }

    @Test func closingTheConnectionEndsEveryFileStream() async throws {
        let (client, cleanup) = try await Self.connect()
        let changes = try await client.follow(file: "a.md", in: Self.session)
        var iterator = changes.makeAsyncIterator()
        #expect(await iterator.next() == .modified)
        await cleanup()
        #expect(await iterator.next() == nil)
        #expect(await client.fileWatchStreams.isEmpty)
    }

    @Test func readRangeAnswersTheChunk() async throws {
        let (client, cleanup) = try await Self.connect()
        let chunk = try await client.readFileRange(session: Self.session, path: "a.pdf", offset: 4, length: 4)
        #expect(chunk == FileChunk(data: Data([4]), total: 9, version: "v"))
        await cleanup()
    }
}
