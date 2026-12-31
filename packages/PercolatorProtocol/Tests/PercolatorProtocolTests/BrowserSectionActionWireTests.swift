import Foundation
import Testing
import PercolatorProtocol

/// Percolator's section in an issue page (#1707), protocol 268: the event of a person's click and the setting.
@Suite(.timeLimit(.minutes(1))) struct BrowserSectionActionWireTests {
    static let golden = ##"{"event":"browser.sectionAction","payload":{"item":{"key":"a/b#1","reference":"#1","repository":"A/b","tracker":"github","url":"https://github.com/A/b/issues/1"},"sessionID":"h:s","tabID":"h:t"},"seq":5,"type":"evt"}"##

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    @Test func theEventKeepsItsForm() throws {
        let host = HostID(rawValue: "h")
        let item = try #require(WorkItemRecognizer.item(for: "https://github.com/A/b/issues/1"))
        let action = BrowserSectionAction(sessionID: SessionID(host: host, local: "s"), tabID: BrowserTabID(host: host, local: "t"), item: item)
        let envelope = Envelope.event(SequencedEvent(seq: 5, event: .browserSectionAction(action)))
        #expect(try json(envelope) == Self.golden)
        #expect(try decode(Envelope.self, Self.golden) == envelope)
    }

    /// The item is remade from its address: one that names another issue is refused whole.
    @Test func aForgedItemIsRefused() {
        let forged = Self.golden.replacing(#"a/b#1"#, with: #"a/b#2"#)
        #expect(forged != Self.golden)
        #expect(throws: (any Error).self) { try decode(Envelope.self, forged) }
    }

    @Test func theSettingIsAHostKey() throws {
        #expect(HostSettingKey.browserIssueSection == "browser.issueSection")
        let settings = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, browserIssueSection: false)
        #expect(try decode(HostSettings.self, json(settings)) == settings)
        #expect(try decode(HostSettings.self, #"{"xcslotShims":true,"browserIssueSection":"x"}"#).browserIssueSection == nil)
        #expect(try decode(HostSettings.self, #"{"xcslotShims":true}"#).browserIssueSection == nil, "an older daemon")
    }
}
