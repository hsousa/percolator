import Foundation
import Testing
@testable import PercolatorProtocol

/// `AgentNotice.toolUseID` (108, #812): a notice about one tool call, e.g. Claude's auto mode denying it.
@Suite(.timeLimit(.minutes(1))) struct PermissionDenialWireTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    @Test func goldenEventCarriesTheToolUseID() throws {
        let event = AgentEvent.notice(AgentNotice(id: "u", level: .warning, text: "Not run", toolUseID: "toolu_1"))
        let json = String(decoding: try PercolatorJSON.encoder().encode(event), as: UTF8.self)
        #expect(json == #"{"type":"notice","value":{"id":"u","level":"warning","text":"Not run","toolUseID":"toolu_1"}}"#)
        #expect(try decode(AgentEvent.self, json) == event)
    }

    @Test func olderNoticeWithoutTheFieldDecodesNil() throws {
        let notice = try decode(AgentNotice.self, #"{"level":"warning","text":"w"}"#)
        #expect(notice.toolUseID == nil)
        let json = String(decoding: try PercolatorJSON.encoder().encode(notice), as: UTF8.self)
        #expect(json == #"{"level":"warning","text":"w"}"#)
    }

    @Test(arguments: [#"3"#, #"null"#, #"{"a":1}"#, #"["x"]"#, #""""#])
    func malformedToolUseIDDecodesNilAndKeepsTheNotice(_ raw: String) throws {
        let notice = try decode(AgentNotice.self, #"{"level":"warning","text":"w","toolUseID":\#(raw)}"#)
        #expect(notice == AgentNotice(level: .warning, text: "w"))
    }
}
