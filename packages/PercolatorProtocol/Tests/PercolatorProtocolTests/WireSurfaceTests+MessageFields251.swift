import Foundation
@testable import PercolatorProtocol

/// Version 251's message field pins (#1655): 250's plus a panel tree that asks for one more run.
extension WireSurfaceTests {
    static let messageFieldSurfaces251: [String: [String]] = messageFieldSurfaces250.merging([
        "PanelTree": ["badge", "body", "panelAPI", "stale", "then", "toolbar"],
    ]) { $1 }

    /// The keys of 251's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields251() throws -> [String: [String]] {
        let text = #"{"panelAPI":1,"badge":{"text":"1"},"toolbar":[],"body":{"kind":"loading"},"then":{"verb":"copy","text":"x"},"stale":true}"#
        let tree = try PercolatorJSON.decoder().decode(PanelTree.self, from: Data(text.utf8))
        let object = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(tree)) as? [String: Any]
        return ["PanelTree": object?.keys.sorted() ?? []]
    }
}
