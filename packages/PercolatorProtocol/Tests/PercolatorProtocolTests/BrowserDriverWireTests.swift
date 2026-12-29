import Foundation
import Testing
@testable import PercolatorProtocol

/// The agent driving a browser tab (#1679), protocol 258.
@Suite(.timeLimit(.minutes(1))) struct BrowserDriverWireTests {
    static let tab = BrowserTabID(host: HostID(rawValue: "h"), local: "b")
    static let agent = AgentID(host: HostID(rawValue: "h"), local: "a")

    private func json(_ value: some Encodable) throws -> String {
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func decode(_ json: String) throws -> BrowserTab {
        try PercolatorJSON.decoder().decode(BrowserTab.self, from: Data(json.utf8))
    }

    @Test(arguments: [
        (BrowserDriver(agentID: agent), #"{"agentID":"h:a"}"#),
        (BrowserDriver(), "{}"),
    ])
    func theDriverIsGolden(driver: BrowserDriver, golden: String) throws {
        let tab = BrowserTab(id: Self.tab, url: "", driver: driver)
        let text = try json(tab)
        #expect(text == #"{"driver":\#(golden),"id":"h:b","url":""}"#)
        #expect(try decode(text) == tab)
    }

    /// An older daemon sends none; a malformed one never fails the tab; one naming an unreadable agent is still an agent.
    @Test func itIsOptionalAndTolerant() throws {
        #expect(try decode(#"{"id":"h:b","url":""}"#).driver == nil)
        #expect(try decode(#"{"id":"h:b","url":"","driver":"yes"}"#).driver == nil)
        #expect(try decode(#"{"id":"h:b","url":"","driver":null}"#).driver == nil)
        #expect(try decode(#"{"id":"h:b","url":"","driver":{"agentID":7,"later":1}}"#).driver == BrowserDriver())
    }
}
