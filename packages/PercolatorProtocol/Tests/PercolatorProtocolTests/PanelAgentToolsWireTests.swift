import Foundation
import Testing
@testable import PercolatorProtocol

/// `panel.list` and `panel.check` on the wire (209, #1426): their params and answers, and the tolerant decodes.
@Suite(.timeLimit(.minutes(1))) struct PanelAgentToolsWireTests {
    static let host = HostID(rawValue: "h")
    static let session = SessionID(host: host, local: "s")

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(text.utf8))
    }

    private func roundTrip<T: Codable & Equatable>(_ value: T) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: PercolatorJSON.encoder().encode(value))
    }

    @Test func aListRequestCarriesTheSession() throws {
        let list = Envelope.request(id: 1, .panelList(PanelListParams(sessionID: Self.session)))
        #expect(try json(list) == #"{"id":1,"method":"panel.list","params":{"sessionID":"h:s"},"type":"req"}"#)
        #expect(try roundTrip(list) == list)
    }

    @Test func aCheckRequestOmitsAnAbsentEventAndCarriesAPresentOne() throws {
        let bare = Envelope.request(id: 2, .panelCheck(PanelCheckParams(sessionID: Self.session, panel: "git")))
        #expect(try json(bare) == #"{"id":2,"method":"panel.check","params":{"panel":"git","sessionID":"h:s"},"type":"req"}"#)
        #expect(try roundTrip(bare) == bare)
        let full = Envelope.request(id: 3, .panelCheck(PanelCheckParams(
            sessionID: Self.session, panel: "git", props: ["n": .number(2)], state: ["open": .bool(true)],
            event: .object(["kind": .string("input"), "key": .string("q")]))))
        #expect(try json(full) == #"{"id":3,"method":"panel.check","params":{"event":{"key":"q","kind":"input"},"panel":"git","props":{"n":2},"sessionID":"h:s","state":{"open":true}},"type":"req"}"#)
        #expect(try roundTrip(full) == full)
    }

    @Test func thePanelsAnswerRoundTrips() throws {
        let infos = [
            PanelInfo(name: "git", title: "Git", symbol: "arrow.branch", source: .bundled, folder: "/p/git"),
            PanelInfo(name: "mine", source: .project, folder: "/w/.percolator/panels/mine", error: "bad json", needsApproval: true),
        ]
        let response = Envelope.response(id: 4, .panels(infos))
        #expect(try json(response).contains(#""result":{"kind":"panels","value":["#))
        #expect(try roundTrip(response) == response)
        #expect(try json(infos[0]) == #"{"folder":"/p/git","name":"git","needsApproval":false,"source":"bundled","symbol":"arrow.branch","title":"Git"}"#)
    }

    @Test func declaredPropsRoundTripAndAreOmittedWhenNil() throws {
        let info = PanelInfo(name: "issue", source: .host, folder: "/f", props: ["issue": .number(1), "repo": .string("")])
        #expect(try json(info) == #"{"folder":"/f","name":"issue","needsApproval":false,"props":{"issue":1,"repo":""},"source":"host"}"#)
        #expect(try roundTrip(info) == info)
        #expect(try !json(PanelInfo(name: "x", source: .host, folder: "/f")).contains("props"))
    }

    @Test func malformedPropsReadNilAndAnOlderPeersInfoHasNone() throws {
        let malformed = try decode(PanelInfo.self, #"{"name":"x","folder":"/f","props":[1,2]}"#)
        #expect(malformed.props == nil)
        #expect(malformed.name == "x")
        #expect(try decode(PanelInfo.self, #"{"name":"x","folder":"/f","needsApproval":false}"#).props == nil)
    }

    @Test func aCheckedAnswerRoundTrips() throws {
        let tree = try decode(PanelTree.self, #"{"panelAPI":1,"body":{"kind":"loading"}}"#)
        let check = PanelCheckResult(tree: tree, stderr: "warn", milliseconds: 12)
        #expect(try json(check) == #"{"milliseconds":12,"stderr":"warn","tree":{"body":{"kind":"loading"},"panelAPI":1}}"#)
        let response = Envelope.response(id: 5, .panelChecked(check))
        #expect(try json(response).contains(#""result":{"kind":"panelChecked","value":{"#))
        #expect(try roundTrip(response) == response)
        let waiting = PanelCheckResult(approval: PanelApproval(panel: "mine", path: "/f", hash: "h"), problem: .needsNewer)
        #expect(try roundTrip(waiting) == waiting)
    }

    @Test func anUnknownSourceReadsNilAndAMissingNeedsApprovalFalse() throws {
        let info = try decode(PanelInfo.self, #"{"name":"x","folder":"/f","source":"cloud","title":3}"#)
        #expect(info.source == nil)
        #expect(info.needsApproval == false)
        #expect(info.title == nil)
        #expect(info.name == "x" && info.folder == "/f")
        #expect(throws: DecodingError.self) { try decode(PanelInfo.self, #"{"name":"x"}"#) }
    }

    @Test func aMalformedTreeReadsNilAndTheOtherFieldsSurvive() throws {
        let check = try decode(PanelCheckResult.self, #"{"tree":{"panelAPI":"one"},"stderr":"boom","milliseconds":7,"problem":"gone"}"#)
        #expect(check.tree == nil)
        #expect(check.stderr == "boom")
        #expect(check.milliseconds == 7)
        #expect(check.problem == nil)
        #expect(try decode(PanelCheckResult.self, "{}") == PanelCheckResult())
    }
}
