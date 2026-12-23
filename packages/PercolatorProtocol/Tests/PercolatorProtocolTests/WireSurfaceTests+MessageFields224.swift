import Foundation
@testable import PercolatorProtocol

/// Version 224's message field pins (#1430): 223's plus the Customize requests, `PanelComparison` and the `customization` of
/// `PanelInfo` and `PanelView`.
extension WireSurfaceTests {
    static let messageFieldSurfaces224: [String: [String]] = messageFieldSurfaces223.merging([
        "PanelInfo": [
            "approval", "capabilities", "customization", "error", "folder", "lastRun", "name", "needsApproval", "propFields", "propValues",
            "props", "refresh", "shadows", "source", "symbol", "title",
        ],
        "PanelView": [
            "acts", "approval", "customization", "error", "folder", "problem", "running", "sessionID", "tabID", "tree", "updatedAt",
        ],
        "PanelBundledParams": ["panel"],
        "PanelKeepCustomizedParams": ["panel", "version"],
        "PanelComparison": ["files", "panel", "version"],
        "PanelFileChange": ["hunks", "isBinary", "path", "status", "tooLarge"],
    ]) { $1 }

    /// The keys of 224's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields224() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let date = Date(timeIntervalSince1970: 0)
        let approval = PanelApproval(panel: "n", path: "/f", hash: "h")
        let info = PanelInfo(
            name: "n", title: "t", symbol: "s", source: .host, folder: "/f", error: "e", needsApproval: true, props: ["p": .string("a")],
            shadows: .bundled, refresh: PanelRefreshInfo(every: 30, hidden: .paused), lastRun: PanelLastRun(at: date), approval: approval,
            capabilities: [], propFields: [PanelProp(name: "p", defaultValue: .string("a"))], propValues: ["p": .string("a")],
            customization: .outdated)
        let tree = try PercolatorJSON.decoder().decode(PanelTree.self, from: Data(#"{"panelAPI":1,"body":{"kind":"loading"}}"#.utf8))
        let view = PanelView(
            sessionID: session.id, tabID: PanelTabID(host: session.id.host, local: "pn"), tree: tree, running: true,
            error: PanelRunError(message: "m", at: date), updatedAt: date, approval: approval, folder: "/f", problem: .notFound,
            acts: ["k": .running], customization: .bundled)
        let change = PanelFileChange(path: "a.js", status: .modified)
        return try [
            "PanelInfo": keys(info), "PanelView": keys(view), "PanelBundledParams": keys(PanelBundledParams(panel: "p")),
            "PanelKeepCustomizedParams": keys(PanelKeepCustomizedParams(panel: "p", version: "v")),
            "PanelComparison": keys(PanelComparison(panel: "p", version: "v", files: [change])), "PanelFileChange": keys(change),
        ]
    }
}
