import Foundation
import Testing
@testable import PercolatorProtocol

/// Prop choices a panel's program supplies (238, #1569): the descriptor, `panel.choices` and its answer.
@Suite(.timeLimit(.minutes(1))) struct PanelChoicesWireTests {
    private func json(_ value: some Encodable) throws -> String {
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(text.utf8))
    }

    @Test func aPropWithChoicesIsPinnedAndTakesAnyText() throws {
        let prop = PanelProp(name: "view", defaultValue: .string(""), choices: PanelPropChoices(dependsOn: ["project"]))
        #expect(try json(prop) == #"{"ask":false,"choices":{"dependsOn":["project"]},"default":"","kind":"text","name":"view"}"#)
        #expect(try decode(PanelProp.self, json(prop)) == prop)
        #expect(prop.accepts(.string("not listed")) && prop.parse("typed") == .string("typed"))
        #expect(try decode(PanelProp.self, #"{"name":"a","default":"","choices":7}"#).choices == nil)
        #expect(try decode(PanelProp.self, #"{"name":"a","default":"","choices":{}}"#).choices == PanelPropChoices())
    }

    @Test func theRequestIsPinnedAndAMalformedScopeNeverWidens() throws {
        let host = HostID(rawValue: "h")
        let request = Request.panelChoices(PanelChoicesParams(
            projectID: ProjectID(host: host, local: "p"), panel: "board", prop: "view", values: ["project": .string("P1")],
            ask: PanelChoicesAsk(form: "f", number: 2)))
        let envelope = Envelope.request(id: 3, request)
        #expect(try json(envelope)
            == #"{"id":3,"method":"panel.choices","params":{"ask":{"form":"f","number":2},"panel":"board","projectID":"h:p","prop":"view","values":{"project":"P1"}},"type":"req"}"#)
        #expect(try decode(Envelope.self, json(envelope)) == envelope)
        #expect(throws: DecodingError.self) { try decode(PanelChoicesParams.self, #"{"panel":"a","prop":"b","sessionID":7}"#) }
        #expect(!ProtocolFeature.isSupported(method: "panel.choices", byPeer: 237) && ProtocolFeature.isSupported(method: "panel.choices", byPeer: 238))
    }

    @Test func theAnswerIsPinnedAndDropsBadChoices() throws {
        let response = Envelope.response(id: 4, .panelChoices(PanelChoices(options: [PanelOption(value: "v", title: "T")])))
        #expect(try json(response).contains(#""result":{"kind":"panelChoices","value":{"options":[{"title":"T","value":"v"}]}}"#))
        #expect(try decode(Envelope.self, json(response)) == response)
        #expect(try decode(PanelChoices.self, #"{"options":[{"value":"a"},{"value":"b","title":"B"}],"error":4}"#)
            == PanelChoices(options: [PanelOption(value: "b", title: "B")]))
    }
}
