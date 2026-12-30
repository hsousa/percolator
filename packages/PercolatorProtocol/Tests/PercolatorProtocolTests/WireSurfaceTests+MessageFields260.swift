import Foundation
@testable import PercolatorProtocol

/// Version 260's message field pins (#1656): 259's plus a panel toolbar's menu, defaults, prominence and option sections.
extension WireSurfaceTests {
    static let messageFieldSurfaces260: [String: [String]] = messageFieldSurfaces259.merging([
        "PanelChoice": ["default", "id", "options", "prominent", "title", "value"],
        "PanelToggle": ["default", "id", "symbol", "title", "value"],
        "PanelToolbarMenu": ["id", "items", "symbol", "title"],
        "PanelOption": ["section", "shortTitle", "symbol", "title", "value"],
    ]) { $1 }

    /// The keys of 260's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields260() throws -> [String: [String]] {
        func keys<Value: Codable>(_: Value.Type, _ text: String) throws -> [String] {
            let value = try PercolatorJSON.decoder().decode(Value.self, from: Data(text.utf8))
            return (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return try [
            "PanelChoice": keys(PanelChoice.self, #"{"id":"a","title":"A","value":"v","default":"v","prominent":true,"options":[]}"#),
            "PanelToggle": keys(PanelToggle.self, #"{"id":"a","title":"A","symbol":"star","value":true,"default":false}"#),
            "PanelToolbarMenu": keys(PanelToolbarMenu.self, #"{"id":"a","title":"A","symbol":"star","items":[]}"#),
            "PanelOption": keys(PanelOption.self, #"{"value":"v","title":"T","symbol":"star","section":"S","shortTitle":"s"}"#),
        ]
    }
}
