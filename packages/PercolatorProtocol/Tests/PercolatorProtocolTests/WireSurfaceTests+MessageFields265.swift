import Foundation
@testable import PercolatorProtocol

/// Version 265's message field pins (#1567): 264's plus a panel table's columns.
extension WireSurfaceTests {
    static let messageFieldSurfaces265: [String: [String]] = messageFieldSurfaces264.merging([
        "PanelTab": ["badge", "id", "panel", "props", "state", "symbol", "tables", "title"],
        "PanelTableColumns": ["hidden", "order", "widths"],
        "PanelSetColumnsParams": ["columns", "sessionID", "tabID", "table"],
    ]) { $1 }

    /// The keys of 265's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields265() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let host = HostID(rawValue: "h"), tab = PanelTabID(host: host, local: "t")
        let columns = PanelTableColumns(widths: ["a": 90], order: ["a"], hidden: ["b": true])
        return try [
            "PanelTab": keys(PanelTab(
                id: tab, panel: "p", props: ["a": .null], state: ["b": .null], title: "T", symbol: "s", badge: PanelBadge(text: "1"),
                tables: ["t": columns])),
            "PanelTableColumns": keys(columns),
            "PanelSetColumnsParams": keys(PanelSetColumnsParams(sessionID: SessionID(host: host, local: "s"), tabID: tab, table: "t", columns: columns)),
        ]
    }
}
