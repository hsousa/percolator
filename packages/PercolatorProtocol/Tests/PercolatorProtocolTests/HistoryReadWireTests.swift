import Foundation
@testable import PercolatorProtocol
import Testing

/// 164 (#1150, ADR 0037): `history.read` and its answer.
@Suite(.timeLimit(.minutes(1))) struct HistoryReadWireTests {
    static func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    static func encoded(_ value: some Encodable) throws -> String {
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    static let host = HostID(rawValue: "studio")
    static let page = #""agentID":"studio:a1","conversationID":"c1","current":true,"sessionID":"studio:s1","total":9"#

    @Test func requestIsGolden() throws {
        let params = HistoryReadParams(
            sessionID: SessionID(host: Self.host, local: "s1"), agentID: AgentID(host: Self.host, local: "a1"), conversationID: "c1",
            around: 4, before: 8, after: 2, limit: 10
        )
        let request = Envelope.request(id: 6, .historyRead(params))
        let json = #"{"id":6,"method":"history.read","params":{"after":2,"agentID":"studio:a1","around":4,"before":8,"conversationID":"c1","limit":10,"sessionID":"studio:s1"},"type":"req"}"#
        #expect(try Self.encoded(request) == json)
        #expect(try Self.decode(Envelope.self, json) == request)
        #expect(try Self.encoded(Envelope.request(id: 7, .historyRead(HistoryReadParams()))) == #"{"id":7,"method":"history.read","params":{},"type":"req"}"#)
    }

    @Test(arguments: [#""sessionID":7"#, #""sessionID":"no-colon""#, #""agentID":{}"#, #""around":"3""#, #""limit":"3""#, #""before":true"#])
    func aMalformedFieldFailsTheRequest(field: String) {
        #expect(throws: (any Error).self) { try Self.decode(HistoryReadParams.self, "{\(field)}") }
    }

    @Test func answerRoundTrips() throws {
        let tool = HistoryReadTool(name: "Bash", input: "ls", result: "ok", isError: false, omittedBytes: 3)
        let page = HistoryReadPage(
            agentID: AgentID(host: Self.host, local: "a1"), sessionID: SessionID(host: Self.host, local: "s1"), conversationID: "c1",
            current: true, total: 9, entries: [
                HistoryReadEntry(position: 2, role: .user, text: "hi"),
                HistoryReadEntry(position: 3, role: .assistant, time: Date(timeIntervalSince1970: 0.25), text: "yo", tools: [tool], omittedBytes: 5),
            ], earlier: 2, later: 3, sessionName: "Fix", projectName: "Percolator", archived: true
        )
        let json = #"{"id":6,"ok":true,"result":{"kind":"historyRead","value":{"agentID":"studio:a1","archived":true,"conversationID":"c1","current":true,"earlier":2,"entries":[{"position":2,"role":"user","text":"hi"},{"omittedBytes":5,"position":3,"role":"assistant","text":"yo","time":"1970-01-01T00:00:00.250Z","tools":[{"input":"ls","isError":false,"name":"Bash","omittedBytes":3,"result":"ok"}]}],"later":3,"projectName":"Percolator","sessionID":"studio:s1","sessionName":"Fix","total":9}},"type":"res"}"#
        let envelope = Envelope.response(id: 6, .historyRead(page))
        #expect(try Self.encoded(envelope) == json)
        #expect(try Self.decode(Envelope.self, json) == envelope)
    }

    @Test func aBareAnswerOmitsTheOptionals() throws {
        let page = HistoryReadPage(
            agentID: AgentID(host: Self.host, local: "a1"), sessionID: SessionID(host: Self.host, local: "s1"), conversationID: "c1",
            current: false, total: 0, entries: []
        )
        #expect(try Self.encoded(page) == #"{"agentID":"studio:a1","conversationID":"c1","current":false,"entries":[],"sessionID":"studio:s1","total":0}"#)
    }

    @Test func aMalformedEntryDropsAlone() throws {
        let page = try Self.decode(HistoryReadPage.self, "{\(Self.page),\"entries\":[{\"position\":\"x\",\"role\":\"user\",\"text\":\"a\"},{\"position\":1,\"role\":\"user\"},{\"position\":2,\"role\":\"user\",\"text\":\"ok\"}]}")
        #expect(page.entries.map(\.position) == [2])
    }

    @Test func malformedDecorationsReadNil() throws {
        let page = try Self.decode(
            HistoryReadPage.self, "{\(Self.page),\"entries\":[],\"earlier\":\"x\",\"later\":{},\"sessionName\":4,\"projectName\":[],\"archived\":\"yes\"}"
        )
        #expect(page.earlier == nil)
        #expect(page.later == nil)
        #expect(page.sessionName == nil)
        #expect(page.projectName == nil)
        #expect(page.archived == nil)
        #expect(page.total == 9)
    }

    @Test func aMissingRequiredFieldFailsThePage() {
        #expect(throws: (any Error).self) { try Self.decode(HistoryReadPage.self, #"{"agentID":"studio:a1","entries":[]}"#) }
        #expect(throws: (any Error).self) { try Self.decode(HistoryReadPage.self, "{\(Self.page)}") }
    }

    @Test func aNewerRoleAndBadEntryDecorationsDecodeTolerantly() throws {
        let entry = try Self.decode(
            HistoryReadEntry.self, #"{"position":1,"role":"summary","text":"t","time":"x","omittedBytes":"y","tools":"z"}"#
        )
        #expect(entry.role == .unknown)
        #expect(entry.time == nil)
        #expect(entry.omittedBytes == nil)
        #expect(entry.tools == nil)
        #expect(try Self.decode(HistoryReadRole.self, #""notice""#) == .notice)
    }

    @Test func aMalformedToolDropsAlone() throws {
        let entry = try Self.decode(
            HistoryReadEntry.self, #"{"position":1,"role":"assistant","text":"t","tools":[{"input":"a"},{"name":"Read","input":"b","result":"c"}]}"#
        )
        #expect(entry.tools?.map(\.name) == ["Read"])
        #expect(entry.tools?.first?.result == "c")
    }

    @Test func aToolReadsBadDecorationsAsNone() throws {
        let tool = try Self.decode(HistoryReadTool.self, #"{"name":"Bash","input":3,"result":4,"isError":"x","omittedBytes":"y"}"#)
        #expect(tool.input.isEmpty)
        #expect(tool.result == nil)
        #expect(tool.isError == nil)
        #expect(tool.omittedBytes == nil)
    }
}
