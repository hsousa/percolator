import Foundation
import Testing
@testable import PercolatorProtocol

/// Sleeping browser tabs (#1666, ADR 0070), protocol 254.
@Suite(.timeLimit(.minutes(1))) struct BrowserSleepWireTests {
    static let tab = BrowserTabID(host: HostID(rawValue: "h"), local: "b")

    private func json(_ value: some Encodable) throws -> String {
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    @Test(arguments: [
        (Request.browserSetKeepAwake(BrowserSetKeepAwakeParams(tabID: tab, keepAwake: true)),
         #""browser.setKeepAwake","params":{"keepAwake":true,"tabID":"h:b"}"#),
        (.browserSleepPicture(BrowserTabTarget(tabID: tab)), #""browser.sleepPicture","params":{"tabID":"h:b"}"#),
    ])
    func requestsAreGoldenAndGated(request: Request, golden: String) throws {
        let text = try json(Envelope.request(id: 1, request))
        #expect(text == #"{"id":1,"method":\#(golden),"type":"req"}"#)
        #expect(try decode(Envelope.self, text) == .request(id: 1, request))
        #expect(ProtocolFeature.refusal(for: request, peerVersion: 253)?.code == .unsupported)
        #expect(ProtocolFeature.refusal(for: request, peerVersion: 254) == nil)
    }

    @Test(arguments: [Data([1, 2]), nil]) func thePictureRoundTrips(data: Data?) throws {
        let envelope = Envelope.response(id: 1, .browserSleepPicture(BrowserSleepPicture(data: data)))
        #expect(try decode(Envelope.self, json(envelope)) == envelope)
    }

    @Test func aTabsSleepFieldsAreOptionalAndTolerant() throws {
        let tab = BrowserTab(id: Self.tab, url: "", asleep: true, keepAwake: true)
        #expect(try decode(BrowserTab.self, json(tab)) == tab)
        let old = try decode(BrowserTab.self, #"{"id":"h:b","url":""}"#)
        #expect(old.asleep == nil && old.keepAwake == nil)
        let bad = try decode(BrowserTab.self, #"{"id":"h:b","url":"","asleep":"yes","keepAwake":3}"#)
        #expect(bad == old)
    }

    @Test func theSettingIsAHostKey() throws {
        #expect(HostSettingKey.browserSleepTabs == "browser.sleepTabs")
        let settings = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, browserSleepTabs: false)
        #expect(try decode(HostSettings.self, json(settings)) == settings)
        #expect(try decode(HostSettings.self, #"{"xcslotShims":true,"browserSleepTabs":"x"}"#).browserSleepTabs == nil)
    }
}
