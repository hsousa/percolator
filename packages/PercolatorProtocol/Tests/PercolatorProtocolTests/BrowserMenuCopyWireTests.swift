import Foundation
import Testing
@testable import PercolatorProtocol

/// 176 (#1228): `BrowserMenuItem.copy` = text the viewer puts on its own pasteboard when the item is chosen (Copy Link;
/// the browser host never touches a clipboard). Omitted when nil; a malformed value decodes nil, never fails the menu.
@Suite(.timeLimit(.minutes(1))) struct BrowserMenuCopyWireTests {
    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode(_ raw: String) throws -> BrowserMenuItem {
        try PercolatorJSON.decoder().decode(BrowserMenuItem.self, from: Data(raw.utf8))
    }

    @Test func copyRoundTripsAndIsOmittedWhenNil() throws {
        let item = BrowserMenuItem(title: "Copy Link", copy: "mailto:a@b.test?q=1")
        #expect(try json(item) == #"{"checked":false,"copy":"mailto:a@b.test?q=1","enabled":true,"separator":false,"title":"Copy Link"}"#)
        #expect(try decode(json(item)) == item)
        #expect(try json(BrowserMenuItem(title: "Back")) == #"{"checked":false,"enabled":true,"separator":false,"title":"Back"}"#)
    }

    @Test func anOlderDaemonsItemAndAMalformedCopyDecodeAsNil() throws {
        #expect(try decode(#"{"checked":false,"enabled":true,"separator":false,"title":"Back"}"#).copy == nil)
        #expect(try decode(#"{"checked":false,"copy":7,"enabled":true,"separator":false,"title":"Copy Link"}"#).copy == nil)
        #expect(try decode(#"{"checked":false,"copy":"","enabled":true,"separator":false,"title":"Copy Link"}"#).copy == nil)
        // The rest still decodes as strictly as before.
        #expect(throws: (any Error).self) { try decode(#"{"copy":"x","enabled":true}"#) }
    }
}
