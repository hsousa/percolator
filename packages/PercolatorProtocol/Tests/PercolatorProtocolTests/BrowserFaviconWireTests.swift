import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct BrowserFaviconWireTests {
    static let tab = BrowserTabID(host: HostID(rawValue: "h"), local: "b")
    /// A PNG signature and a few bytes (only the signature and size are checked, never decoded here).
    static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])

    private func decodeTab(_ json: String) throws -> BrowserTab {
        try PercolatorJSON.decoder().decode(BrowserTab.self, from: Data(json.utf8))
    }

    @Test func aTabCarriesItsFaviconAsBase64PNG() throws {
        let tab = BrowserTab(id: Self.tab, url: "u", favicon: Self.png)
        let data = try PercolatorJSON.encoder().encode(tab)
        #expect(String(decoding: data, as: UTF8.self).contains(#""favicon":"iVBORw0KGgoBAgM=""#))
        #expect(try PercolatorJSON.decoder().decode(BrowserTab.self, from: data) == tab)
    }

    @Test func aNilFaviconIsOmittedAndAnOlderFileDecodesNil() throws {
        let data = try PercolatorJSON.encoder().encode(BrowserTab(id: Self.tab, url: "u"))
        #expect(!String(decoding: data, as: UTF8.self).contains("favicon"))
        #expect(try decodeTab(#"{"id":"h:b","url":"u"}"#).favicon == nil)
    }

    @Test func aHostileFaviconDecodesNilWithoutFailingTheTab() throws {
        let oversize = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(count: BrowserFavicon.maxBytes)
        let notPNG = Data("GIF89a-not-a-png".utf8)
        for raw in [#""%%%""#, "3", "true", "{}", "null", #""""#, #""iVBORw0KGgo=""#,
                    "\"\(oversize.base64EncodedString())\"", "\"\(notPNG.base64EncodedString())\""] {
            let tab = try decodeTab(#"{"id":"h:b","url":"u","title":"t","favicon":\#(raw)}"#)
            #expect(tab.favicon == nil, "\(raw.prefix(20))")
            #expect(tab.title == "t")
        }
    }

    @Test func validityNeedsThePNGSignatureABodyAndTheCap() {
        let signature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        #expect(BrowserFavicon.isValid(Self.png))
        #expect(BrowserFavicon.isValid(signature + Data(count: BrowserFavicon.maxBytes - signature.count)))
        #expect(!BrowserFavicon.isValid(signature + Data(count: BrowserFavicon.maxBytes - signature.count + 1)))
        #expect(!BrowserFavicon.isValid(signature))
        #expect(!BrowserFavicon.isValid(Data()))
        #expect(!BrowserFavicon.isValid(Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4, 5])))
        #expect(BrowserFavicon.maxBytes == 16 * 1024)
    }
}
