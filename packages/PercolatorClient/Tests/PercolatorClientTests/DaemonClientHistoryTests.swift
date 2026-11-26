import Foundation
import Network
import PercolatorProtocol
import Testing
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct DaemonClientHistoryTests {
    static let hit = HistorySearchHit(
        agentID: AgentID(host: HostID(rawValue: "h"), local: "a"), sessionID: SessionID(host: HostID(rawValue: "h"), local: "s"),
        conversationID: "c", current: true, position: 4, role: .user, time: nil, snippet: "found", matches: [])

    /// Answers a search for "found" with one hit, one for "refused" with a failure, any other with the wrong result.
    private static func connect() async throws -> (DaemonClient, @Sendable () async -> Void) {
        let path = "/tmp/percolator-history-\(UUID().uuidString.prefix(6).lowercased()).sock"
        let (listener, peer) = try await TerminalPeer.start(path: path) { connection, id, request in
            guard case .historySearch(let params) = request else { return }
            switch params.query {
            case "found": try await TerminalPeer.reply(connection, id, .historySearch(HistorySearchResults(hits: [hit])))
            case "refused":
                try await TerminalPeer.reply(connection, id, .failure(ProtocolError(code: .invalidRequest, message: "no database")))
            default: try await TerminalPeer.reply(connection, id, .accepted)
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

    @Test func aSearchAnswersItsHitsAndThrowsRefusals() async throws {
        let (client, cleanup) = try await Self.connect()
        #expect(try await client.searchHistory(HistorySearchParams(query: "found")).hits == [Self.hit])
        await #expect(throws: ProtocolError(code: .invalidRequest, message: "no database")) {
            _ = try await client.searchHistory(HistorySearchParams(query: "refused"))
        }
        await #expect(throws: ClientError.unexpectedResponse) {
            _ = try await client.searchHistory(HistorySearchParams(query: "odd"))
        }
        await cleanup()
    }
}
