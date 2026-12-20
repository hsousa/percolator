import Foundation
@testable import PercolatorProtocol

/// Version 215's message field pins (#1478): 214's plus `PanelApproval.capabilities`, `PanelInfo.capabilities`,
/// `PanelCheckResult.warnings` and `PanelLastRun.warnings`.
extension WireSurfaceTests {
    static let messageFieldSurfaces215: [String: [String]] = messageFieldSurfaces214.merging([
        "PanelApproval": ["capabilities", "changed", "hash", "panel", "path"],
        "PanelInfo": [
            "approval", "capabilities", "error", "folder", "lastRun", "name", "needsApproval", "props", "refresh", "shadows", "source", "symbol", "title",
        ],
        "PanelCheckResult": ["approval", "error", "milliseconds", "picture", "pictureProblem", "problem", "stderr", "tree", "warnings"],
        "PanelLastRun": ["at", "error", "milliseconds", "stderr", "warnings"],
    ]) { _, added in added }

    /// The keys of 215's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields215() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let date = Date(timeIntervalSince1970: 0)
        let approval = PanelApproval(panel: "n", path: "/f", hash: "h", changed: false, capabilities: ["terminal.run"])
        let lastRun = PanelLastRun(at: date, milliseconds: 5, error: PanelRunError(message: "m", at: date), stderr: "e", warnings: ["w"])
        let refresh = PanelRefreshInfo(every: 30, hidden: .paused)
        let info = PanelInfo(
            name: "n", title: "t", symbol: "s", source: .project, folder: "/f", error: "e", needsApproval: true, props: ["issue": .number(1)],
            shadows: .host, refresh: refresh, lastRun: lastRun, approval: approval, capabilities: ["terminal.run"])
        let tree = try PercolatorJSON.decoder().decode(PanelTree.self, from: Data(#"{"panelAPI":1,"body":{"kind":"loading"}}"#.utf8))
        let checked = PanelCheckResult(
            tree: tree, error: PanelRunError(message: "m", at: date), stderr: "s", milliseconds: 1,
            approval: approval, problem: .needsNewer, picture: Data([1]), pictureProblem: "p", warnings: ["w"])
        return try [
            "PanelApproval": keys(approval), "PanelInfo": keys(info), "PanelCheckResult": keys(checked), "PanelLastRun": keys(lastRun),
        ]
    }
}
