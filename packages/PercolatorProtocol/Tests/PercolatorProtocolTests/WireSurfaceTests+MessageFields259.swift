import Foundation
@testable import PercolatorProtocol

/// Version 259's message field pins (#1663): 258's plus `panel.image`, `panel.setImageHost` and the `imageHosts` of `PanelView` and
/// `PanelInfo`.
extension WireSurfaceTests {
    static let messageFieldSurfaces259: [String: [String]] = messageFieldSurfaces258.merging([
        "PanelImageParams": ["sessionID", "tabID", "url"],
        "PanelImage": ["data", "message", "state"],
        "PanelImageHostParams.tab": ["allowed", "host", "sessionID", "tabID"],
        "PanelImageHostParams.panel": ["allowed", "host", "panel", "projectID"],
        "PanelInfo": [
            "approval", "capabilities", "customization", "error", "folder", "imageHosts", "lastRun", "name", "needsApproval", "propFields",
            "propValues", "props", "refresh", "shadows", "source", "symbol", "title",
        ],
        "PanelView": [
            "acts", "approval", "customization", "error", "folder", "imageHosts", "problem", "running", "sessionID", "tabID", "tree", "updatedAt",
        ],
    ]) { $1 }

    /// The keys of 259's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields259() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let date = Date(timeIntervalSince1970: 0)
        let tab = PanelTabID(host: session.id.host, local: "pn")
        let approval = PanelApproval(panel: "n", path: "/f", hash: "h")
        let info = PanelInfo(
            name: "n", title: "t", symbol: "s", source: .host, folder: "/f", error: "e", needsApproval: true, props: ["p": .string("a")],
            shadows: .bundled, refresh: PanelRefreshInfo(every: 30, hidden: .paused), lastRun: PanelLastRun(at: date), approval: approval,
            capabilities: [], propFields: [PanelProp(name: "p", defaultValue: .string("a"))], propValues: ["p": .string("a")],
            customization: .outdated, imageHosts: ["a.example"])
        let tree = try PercolatorJSON.decoder().decode(PanelTree.self, from: Data(#"{"panelAPI":1,"body":{"kind":"loading"}}"#.utf8))
        let view = PanelView(
            sessionID: session.id, tabID: tab, tree: tree, running: true, error: PanelRunError(message: "m", at: date), updatedAt: date,
            approval: approval, folder: "/f", problem: .notFound, acts: ["k": .running], customization: .bundled, imageHosts: ["a.example"])
        return try [
            "PanelImageParams": keys(PanelImageParams(sessionID: session.id, tabID: tab, url: "u")),
            "PanelImage": keys(PanelImage(state: .loaded, data: Data([1]), message: "m")),
            "PanelImageHostParams.tab": keys(PanelImageHostParams(sessionID: session.id, tabID: tab, host: "a.example", allowed: true)),
            "PanelImageHostParams.panel": keys(PanelImageHostParams(panel: "p", projectID: project.id, host: "a.example", allowed: false)),
            "PanelInfo": keys(info), "PanelView": keys(view),
        ]
    }
}
