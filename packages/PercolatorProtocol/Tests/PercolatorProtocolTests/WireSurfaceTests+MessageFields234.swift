import Foundation
@testable import PercolatorProtocol

/// Version 234's message field pins (#1566): 233's plus a board card's detail.
extension WireSurfaceTests {
    static let messageFieldSurfaces234: [String: [String]] = messageFieldSurfaces232.merging([
        "PanelTile": [
            "accessories", "actions", "badges", "detail", "disabled", "icon", "id", "lazyDetail", "subtitle", "title",
        ],
    ]) { $1 }

    /// The keys of a card with every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields234() throws -> [String: [String]] {
        let card = try PercolatorJSON.decoder().decode(PanelTile.self, from: Data(#"""
        {"id":"c","title":"C","subtitle":"S","icon":{"symbol":"circle"},"badges":[],"accessories":[],"actions":[],"disabled":false,
         "detail":{"kind":"loading"},"lazyDetail":true}
        """#.utf8))
        let json = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(card)) as? [String: Any]
        return ["PanelTile": json?.keys.sorted() ?? []]
    }
}
