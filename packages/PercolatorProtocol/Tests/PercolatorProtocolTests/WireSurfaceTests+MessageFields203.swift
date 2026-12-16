import Foundation
@testable import PercolatorProtocol

/// Version 203's message field pins (#1417): 202's plus `panel.trust` and a view's pending approval.
extension WireSurfaceTests {
    static let messageFieldSurfaces203: [String: [String]] = messageFieldSurfaces202.merging([
        "PanelTrustParams": ["hash", "panel", "sessionID"],
        "PanelApproval": ["changed", "hash", "panel", "path"],
        "PanelView": ["approval", "error", "running", "sessionID", "tabID", "tree", "updatedAt"],
    ]) { _, added in added }

    /// The keys of 203's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields203() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let tabID = PanelTabID(host: session.id.host, local: "pn")
        let tree = try PercolatorJSON.decoder().decode(PanelTree.self, from: Data(#"{"panelAPI":1,"body":{"kind":"loading"}}"#.utf8))
        let date = Date(timeIntervalSince1970: 0)
        let approval = PanelApproval(panel: "p", path: "/p", hash: "h", changed: true)
        return try [
            "PanelTrustParams": keys(PanelTrustParams(sessionID: session.id, panel: "p", hash: "h")),
            "PanelApproval": keys(approval),
            "PanelView": keys(PanelView(
                sessionID: session.id, tabID: tabID, tree: tree, running: true, error: PanelRunError(message: "m", at: date), updatedAt: date,
                approval: approval)),
        ]
    }
}
