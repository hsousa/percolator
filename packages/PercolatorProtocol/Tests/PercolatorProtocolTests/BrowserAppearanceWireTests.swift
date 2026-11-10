import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct BrowserAppearanceWireTests {
    static let tab = BrowserTabID(host: HostID(rawValue: "h"), local: "b")

    private func decodeTab(_ json: String) throws -> BrowserTab {
        try PercolatorJSON.decoder().decode(BrowserTab.self, from: Data(json.utf8))
    }

    @Test func aTabRoundTripsItsAppearance() throws {
        for appearance in [BrowserAppearance.light, .dark] {
            let tab = BrowserTab(id: Self.tab, url: "u", appearance: appearance)
            let data = try PercolatorJSON.encoder().encode(tab)
            #expect(try PercolatorJSON.decoder().decode(BrowserTab.self, from: data) == tab)
            #expect(String(decoding: data, as: UTF8.self).contains(#""appearance":"\#(appearance.rawValue)""#))
        }
    }

    @Test func aNilAppearanceIsOmittedAndAnOlderFileDecodesNil() throws {
        let data = try PercolatorJSON.encoder().encode(BrowserTab(id: Self.tab, url: "u"))
        #expect(!String(decoding: data, as: UTF8.self).contains("appearance"))
        #expect(try decodeTab(#"{"id":"h:b","url":"u"}"#).appearance == nil)
    }

    @Test func anUnknownOrMalformedAppearanceDecodesNilWithoutFailingTheTab() throws {
        for raw in [#""sepia""#, "3", "true", "{}", "null"] {
            let tab = try decodeTab(#"{"id":"h:b","url":"u","title":"t","appearance":\#(raw)}"#)
            #expect(tab.appearance == nil)
            #expect(tab.title == "t")
        }
    }

    @Test func theRequestRoundTripsWithItsMethodAndCarriesNilAsAbsent() throws {
        let set = Request.browserSetAppearance(BrowserSetAppearanceParams(tabID: Self.tab, appearance: .light))
        let clear = Request.browserSetAppearance(BrowserSetAppearanceParams(tabID: Self.tab, appearance: nil))
        #expect(set.method == "browser.setAppearance")
        for request in [set, clear] {
            let envelope = Envelope.request(id: 4, request)
            let data = try PercolatorJSON.encoder().encode(envelope)
            #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: data) == envelope)
        }
        let params = try PercolatorJSON.decoder().decode(BrowserSetAppearanceParams.self, from: Data(#"{"tabID":"h:b"}"#.utf8))
        #expect(params.appearance == nil)
        #expect(throws: DecodingError.self) {
            try PercolatorJSON.decoder().decode(BrowserSetAppearanceParams.self, from: Data(#"{"tabID":"h:b","appearance":"sepia"}"#.utf8))
        }
    }

    @Test func topBitStreamIDsAreReserved() {
        #expect(TerminalData.isReservedStream(0x8000_0000))
        #expect(TerminalData.isReservedStream(0xFFFF_FFFF))
        #expect(!TerminalData.isReservedStream(0x4000_0001))
        #expect(!TerminalData.isReservedStream(1))
    }
}
