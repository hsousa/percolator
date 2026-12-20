import Foundation
import Testing
@testable import PercolatorProtocol

/// Panel capabilities and check warnings on the wire (215, #1478): all optional and lossy.
@Suite(.timeLimit(.minutes(1))) struct PanelCapabilitiesWireTests {
    private func json(_ value: some Encodable) throws -> String {
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(text.utf8))
    }

    @Test func anApprovalWithCapabilitiesRoundTripsAsGoldenJSON() throws {
        let approval = PanelApproval(panel: "p", path: "/f", hash: "h", changed: true, capabilities: ["terminal.run", "open.url"])
        let text = try json(approval)
        #expect(text == #"{"capabilities":["terminal.run","open.url"],"changed":true,"hash":"h","panel":"p","path":"/f"}"#)
        #expect(try decode(PanelApproval.self, text) == approval)
    }

    @Test func anOlderApprovalWithoutCapabilitiesDecodesNil() throws {
        let approval = try decode(PanelApproval.self, #"{"changed":false,"hash":"h","panel":"p","path":"/f"}"#)
        #expect(approval.capabilities == nil)
        #expect(!(try json(approval)).contains("capabilities"))
    }

    @Test func aMalformedApprovalCapabilitiesDecodesNilWithoutFailing() throws {
        let approval = try decode(PanelApproval.self, #"{"capabilities":5,"changed":false,"hash":"h","panel":"p","path":"/f"}"#)
        #expect(approval.capabilities == nil)
        #expect(approval.hash == "h")
    }

    @Test func aPanelInfoCapabilitiesRoundTripsAndToleratesTheOlderAndMalformedForms() throws {
        let info = PanelInfo(name: "n", source: .project, folder: "/f", capabilities: ["terminal.run"])
        let text = try json(info)
        #expect(text.contains(#""capabilities":["terminal.run"]"#))
        #expect(try decode(PanelInfo.self, text) == info)
        #expect(try decode(PanelInfo.self, #"{"folder":"/f","name":"n","source":"project"}"#).capabilities == nil)
        let malformed = try decode(PanelInfo.self, #"{"capabilities":{"a":1},"folder":"/f","name":"n","source":"project"}"#)
        #expect(malformed.capabilities == nil)
        #expect(malformed.name == "n")
    }

    @Test func aCheckResultWarningsRoundTripsAndToleratesTheOlderAndMalformedForms() throws {
        let tree = try decode(PanelTree.self, #"{"panelAPI":1,"body":{"kind":"loading"}}"#)
        let result = PanelCheckResult(tree: tree, milliseconds: 3, warnings: ["undeclared verb"])
        let text = try json(result)
        #expect(text.contains(#""warnings":["undeclared verb"]"#))
        #expect(try decode(PanelCheckResult.self, text) == result)
        #expect(try decode(PanelCheckResult.self, #"{"milliseconds":3}"#).warnings == nil)
        let malformed = try decode(PanelCheckResult.self, #"{"milliseconds":3,"warnings":7}"#)
        #expect(malformed.warnings == nil)
        #expect(malformed.milliseconds == 3)
    }

    @Test func aLastRunWarningsRoundTripsAndToleratesTheOlderAndMalformedForms() throws {
        let run = PanelLastRun(at: Date(timeIntervalSince1970: 0), milliseconds: 9, warnings: ["w"])
        let text = try json(run)
        #expect(text == #"{"at":"1970-01-01T00:00:00.000Z","milliseconds":9,"warnings":["w"]}"#)
        #expect(try decode(PanelLastRun.self, text) == run)
        #expect(try decode(PanelLastRun.self, #"{"at":"1970-01-01T00:00:00.000Z"}"#).warnings == nil)
        let malformed = try decode(PanelLastRun.self, #"{"at":"1970-01-01T00:00:00.000Z","milliseconds":9,"warnings":"x"}"#)
        #expect(malformed.warnings == nil)
        #expect(malformed.milliseconds == 9)
    }
}
