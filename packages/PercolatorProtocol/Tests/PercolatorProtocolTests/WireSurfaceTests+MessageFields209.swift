import Foundation
@testable import PercolatorProtocol

/// Version 209's message field pins (#1426): 208's plus `panel.list` and `panel.check`'s params and answers.
extension WireSurfaceTests {
    static let messageFieldSurfaces209: [String: [String]] = messageFieldSurfaces208.merging([
        "PanelListParams": ["sessionID"],
        "PanelInfo": ["error", "folder", "name", "needsApproval", "source", "symbol", "title"],
        "PanelCheckParams": ["event", "panel", "props", "sessionID", "state"],
        "PanelCheckResult": ["approval", "error", "milliseconds", "problem", "stderr", "tree"],
    ]) { _, added in added }

    /// The keys of 209's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields209() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let date = Date(timeIntervalSince1970: 0)
        let tree = try PercolatorJSON.decoder().decode(PanelTree.self, from: Data(#"{"panelAPI":1,"body":{"kind":"loading"}}"#.utf8))
        let list = PanelListParams(sessionID: session.id)
        let info = PanelInfo(
            name: "n", title: "t", symbol: "s", source: .host, folder: "/f", error: "e", needsApproval: true)
        let check = PanelCheckParams(
            sessionID: session.id, panel: "n", props: ["a": .string("b")], state: ["a": .string("b")], event: .string("open"))
        let checked = PanelCheckResult(
            tree: tree, error: PanelRunError(message: "m", at: date), stderr: "s", milliseconds: 1,
            approval: PanelApproval(panel: "n", path: "/f", hash: "h"), problem: .needsNewer)
        return try [
            "PanelListParams": keys(list), "PanelInfo": keys(info), "PanelCheckParams": keys(check), "PanelCheckResult": keys(checked),
        ]
    }
}
