import Foundation
@testable import PercolatorProtocol

/// Version 255's message field pins (#1661): 254's plus the sections of a panel's detail.
extension WireSurfaceTests {
    static let messageFieldSurfaces255: [String: [String]] = messageFieldSurfaces254.merging([
        "PanelDetail": ["actions", "fields", "markdown", "monospaced", "sections", "subtitle", "text", "title"],
        "PanelDetailEntry": ["badges", "date", "icon", "id", "markdown", "monospaced", "text", "title"],
        "PanelDetailSection": ["entries", "id", "note", "title"],
    ]) { $1 }

    /// The keys of 255's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields255() throws -> [String: [String]] {
        let text = #"""
        {"title":"T","subtitle":"S","fields":[],"text":"t","monospaced":true,"markdown":true,"actions":[],"sections":[
          {"id":"s","title":"T","note":"N","entries":[{"id":"e","title":"E","icon":{"symbol":"star"},"badges":[],"date":"2026-12-05T12:00:00Z",
            "text":"t","monospaced":true,"markdown":true}]}]}
        """#
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let detail = try PercolatorJSON.decoder().decode(PanelDetail.self, from: Data(text.utf8))
        let section = detail.sections?.first
        return try ["PanelDetail": keys(detail), "PanelDetailSection": keys(section), "PanelDetailEntry": keys(section?.entries.first)]
    }
}
