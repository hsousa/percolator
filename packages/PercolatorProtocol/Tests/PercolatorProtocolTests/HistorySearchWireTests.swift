import Foundation
@testable import PercolatorProtocol
import Testing

/// 148 (#870): `history.search` and its answer.
@Suite(.timeLimit(.minutes(1))) struct HistorySearchWireTests {
    static func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    static func encoded(_ value: some Encodable) throws -> String {
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    static let hit = #""agentID":"studio:a1","conversationID":"c1","current":true,"position":4,"sessionID":"studio:s1","snippet":"a needle""#

    @Test func requestIsGolden() throws {
        let request = Envelope.request(id: 5, .historySearch(HistorySearchParams(
            query: "needle", sessionID: SessionID(host: HostID(rawValue: "studio"), local: "s1"), limit: 10, cursor: "x"
        )))
        let json = #"{"id":5,"method":"history.search","params":{"cursor":"x","limit":10,"query":"needle","sessionID":"studio:s1"},"type":"req"}"#
        #expect(try Self.encoded(request) == json)
        #expect(try Self.decode(Envelope.self, json) == request)
    }

    @Test(arguments: [#""sessionID":7"#, #""agentID":"no-colon""#, #""projectID":{}"#, #""limit":"3""#])
    func aMalformedScopeOrLimitFailsTheRequest(field: String) {
        #expect(throws: (any Error).self) { try Self.decode(HistorySearchParams.self, "{\"query\":\"q\",\(field)}") }
    }

    @Test func answerRoundTrips() throws {
        let results = HistorySearchResults(hits: [HistorySearchHit(
            agentID: AgentID(host: HostID(rawValue: "studio"), local: "a1"), sessionID: SessionID(host: HostID(rawValue: "studio"), local: "s1"),
            conversationID: "c1", current: true, position: 4, role: .tool, time: Date(timeIntervalSince1970: 0.25),
            snippet: "a needle", matches: [HistorySearchMatch(start: 2, length: 6)]
        )], nextCursor: "n")
        let envelope = Envelope.response(id: 5, .historySearch(results))
        #expect(try Self.decode(Envelope.self, Self.encoded(envelope)) == envelope)
        #expect(try Self.encoded(HistorySearchResults(hits: [])) == #"{"hits":[]}"#)
    }

    @Test func aNewerRoleAndBadDecorationsDecodeTolerantly() throws {
        let hit = try Self.decode(HistorySearchHit.self, "{\(Self.hit),\"role\":\"summary\",\"time\":3,\"matches\":\"x\"}")
        #expect(hit.role == .unknown)
        #expect(hit.time == nil)
        #expect(hit.matches.isEmpty)
        #expect(hit.position == 4)
    }

    @Test func aBadHitDropsAlone() throws {
        let results = try Self.decode(
            HistorySearchResults.self, "{\"hits\":[{\"agentID\":1},{\(Self.hit),\"role\":\"user\"}],\"nextCursor\":4}"
        )
        #expect(results.hits.map(\.position) == [4])
        #expect(results.nextCursor == nil)
    }

    @Test func aHitCarriesItsSessionAndProjectNames() throws {
        let hit = HistorySearchHit(
            agentID: AgentID(host: HostID(rawValue: "studio"), local: "a1"), sessionID: SessionID(host: HostID(rawValue: "studio"), local: "s1"),
            conversationID: "c1", current: true, position: 4, role: .user, time: nil, snippet: "a needle", matches: [],
            sessionName: "Fix", projectName: "Percolator", archived: true
        )
        let json = #"{"agentID":"studio:a1","archived":true,"conversationID":"c1","current":true,"matches":[],"position":4,"projectName":"Percolator","role":"user","sessionID":"studio:s1","sessionName":"Fix","snippet":"a needle"}"#
        #expect(try Self.encoded(hit) == json)
        #expect(try Self.decode(HistorySearchHit.self, json) == hit)
    }

    @Test func malformedNamesAndArchivedReadNil() throws {
        let hit = try Self.decode(
            HistorySearchHit.self, "{\(Self.hit),\"role\":\"user\",\"sessionName\":3,\"projectName\":{},\"archived\":\"yes\"}"
        )
        #expect(hit.sessionName == nil)
        #expect(hit.projectName == nil)
        #expect(hit.archived == nil)
        #expect(hit.position == 4)
    }
}
