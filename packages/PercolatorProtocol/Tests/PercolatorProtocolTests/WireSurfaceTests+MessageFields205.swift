import Foundation
@testable import PercolatorProtocol

/// Version 205's message field pins (#1419): 204's plus a panel tab's title, symbol and badge and a view's folder and problem.
extension WireSurfaceTests {
    static let messageFieldSurfaces205: [String: [String]] = messageFieldSurfaces204.merging([
        "PanelTab": ["badge", "id", "panel", "props", "state", "symbol", "title"],
        "PanelView": ["approval", "error", "folder", "problem", "running", "sessionID", "tabID", "tree", "updatedAt"],
    ]) { _, added in added }

    /// The keys of 205's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields205() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let tabID = PanelTabID(host: session.id.host, local: "pn")
        let tree = try PercolatorJSON.decoder().decode(PanelTree.self, from: Data(#"{"panelAPI":1,"body":{"kind":"loading"}}"#.utf8))
        let date = Date(timeIntervalSince1970: 0)
        let approval = PanelApproval(panel: "p", path: "/p", hash: "h", changed: true)
        return try [
            "PanelTab": keys(PanelTab(
                id: tabID, panel: "p", props: ["a": .null], state: ["b": .null], title: "t", symbol: "s",
                badge: PanelBadge(text: "1", role: .attention))),
            "PanelView": keys(PanelView(
                sessionID: session.id, tabID: tabID, tree: tree, running: true, error: PanelRunError(message: "m", at: date), updatedAt: date,
                approval: approval, folder: "/f", problem: .notFound)),
        ]
    }
}
