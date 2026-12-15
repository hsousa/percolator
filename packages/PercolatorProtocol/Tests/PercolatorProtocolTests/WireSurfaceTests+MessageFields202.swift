import Foundation
@testable import PercolatorProtocol

/// Version 202's message field pins (#1416, ADR 0050): 201's plus the panel tab, its requests and its view. The view tree
/// itself is pinned by `PanelWireTests`.
extension WireSurfaceTests {
    static let messageFieldSurfaces202: [String: [String]] = messageFieldSurfaces201.merging([
        "PanelTab": ["id", "panel", "props", "state"],
        "PanelOpenParams": ["panel", "props", "region", "sessionID"],
        "PanelSetStateParams": ["sessionID", "state", "tabID"],
        "PanelActParams": ["input", "sessionID", "tabID"],
        "PanelTabTarget": ["sessionID", "tabID"],
        "PanelMove": ["callback", "card", "from", "index", "to"],
        "PanelView": ["error", "running", "sessionID", "tabID", "tree", "updatedAt"],
        "PanelRunError": ["at", "exitCode", "message", "stderr"],
    ]) { _, added in added }

    /// The keys of 202's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields202() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let tabID = PanelTabID(host: session.id.host, local: "pn")
        let tree = try PercolatorJSON.decoder().decode(PanelTree.self, from: Data(#"{"panelAPI":1,"body":{"kind":"loading"}}"#.utf8))
        let date = Date(timeIntervalSince1970: 0)
        return try [
            "PanelTab": keys(PanelTab(id: tabID, panel: "p", props: ["a": .null], state: ["b": .null])),
            "PanelOpenParams": keys(PanelOpenParams(sessionID: session.id, panel: "p", props: [:], region: .main)),
            "PanelSetStateParams": keys(PanelSetStateParams(sessionID: session.id, tabID: tabID, state: [:])),
            "PanelActParams": keys(PanelActParams(sessionID: session.id, tabID: tabID, input: .detail(row: "r"))),
            "PanelTabTarget": keys(PanelTabTarget(sessionID: session.id, tabID: tabID)),
            "PanelMove": keys(PanelMove(callback: "m", card: "c", from: "a", to: "b", index: 0)),
            "PanelView": keys(PanelView(
                sessionID: session.id, tabID: tabID, tree: tree, running: true, error: PanelRunError(message: "m", at: date), updatedAt: date)),
            "PanelRunError": keys(PanelRunError(message: "m", stderr: "s", exitCode: 1, at: date)),
        ]
    }
}
