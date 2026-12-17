import Foundation
@testable import PercolatorProtocol

/// Version 207's message field pins (#1424): 205's plus a click's key, each tab's acts, and `panel.act`'s answer.
extension WireSurfaceTests {
    static let messageFieldSurfaces207: [String: [String]] = messageFieldSurfaces205.merging([
        "PanelActParams": ["input", "key", "sessionID", "tabID"],
        "PanelView": ["acts", "approval", "error", "folder", "problem", "running", "sessionID", "tabID", "tree", "updatedAt"],
        "PanelActed": ["effect"],
    ]) { _, added in added }

    /// The keys of 207's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields207() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let tabID = PanelTabID(host: session.id.host, local: "pn")
        let tree = try PercolatorJSON.decoder().decode(PanelTree.self, from: Data(#"{"panelAPI":1,"body":{"kind":"loading"}}"#.utf8))
        let date = Date(timeIntervalSince1970: 0)
        let approval = PanelApproval(panel: "p", path: "/p", hash: "h", changed: true)
        return try [
            "PanelActParams": keys(PanelActParams(sessionID: session.id, tabID: tabID, input: .detail(row: "r"), key: "panel-row-r")),
            "PanelView": keys(PanelView(
                sessionID: session.id, tabID: tabID, tree: tree, running: true, error: PanelRunError(message: "m", at: date), updatedAt: date,
                approval: approval, folder: "/f", problem: .notFound, acts: ["k": .running])),
            "PanelActed": keys(PanelActed(effect: .copy("x"))),
        ]
    }
}
