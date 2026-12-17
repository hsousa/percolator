import Foundation
@testable import PercolatorProtocol

/// Version 208's message field pins (#1425): 207's plus a panel run terminal's link and `composer.insert`'s effect.
extension WireSurfaceTests {
    static let messageFieldSurfaces208: [String: [String]] = messageFieldSurfaces207.merging([
        "TerminalInfo": [
            "command", "createdAt", "cwd", "exitCode", "id", "name", "panelRun", "preset", "program", "restoredAt", "signal", "state",
        ],
        "PanelRunLink": ["closeOnSuccess", "name", "tabID"],
        "PanelComposerInsert": ["agentID", "text"],
    ]) { _, added in added }

    /// The keys of 208's new or changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields208() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let link = PanelRunLink(tabID: PanelTabID(host: session.id.host, local: "pn"), name: "Tests", closeOnSuccess: true)
        let full = TerminalInfo(
            id: terminal, name: "n", command: "make", cwd: "/", state: .exited, exitCode: 1, signal: 9,
            createdAt: Date(timeIntervalSince1970: 0), preset: "p", restoredAt: Date(timeIntervalSince1970: 0), program: ["make"], panelRun: link
        )
        let insert = PanelComposerInsert(agentID: AgentID(host: session.id.host, local: "a"), content: .text("x"))
        return try ["TerminalInfo": keys(full), "PanelRunLink": keys(link), "PanelComposerInsert": keys(insert)]
    }
}
