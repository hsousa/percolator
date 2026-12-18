import Foundation
@testable import PercolatorProtocol

/// Version 211's message field pins (#1427, ADR 0052): 210's plus panel pictures (`panel_check`'s screenshot ask and
/// answer, `panel.render`, `panel.render.answer`, `Hello.drawsPanels`).
extension WireSurfaceTests {
    static let messageFieldSurfaces211: [String: [String]] = messageFieldSurfaces210.merging([
        "Hello": [
            "clientKind", "deviceName", "drawsPanels", "invitation", "minimumPeer", "personTicket", "protocolVersion", "restartWhenIdle", "token",
            "transport",
        ],
        "PanelCheckParams": ["event", "panel", "props", "screenshot", "sessionID", "state"],
        "PanelCheckResult": ["approval", "error", "milliseconds", "picture", "pictureProblem", "problem", "stderr", "tree"],
        "PanelPictureRequest": ["appearance", "height", "width"],
        "PanelRender": ["appearance", "height", "state", "token", "tree", "width"],
        "PanelRenderAnswerParams": ["error", "png", "token"],
    ]) { _, added in added }

    /// The keys of 211's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields211() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let date = Date(timeIntervalSince1970: 0)
        let tree = try PercolatorJSON.decoder().decode(PanelTree.self, from: Data(#"{"panelAPI":1,"body":{"kind":"loading"}}"#.utf8))
        let picture = PanelPictureRequest(width: 1, height: 2, appearance: .dark)
        let check = PanelCheckParams(
            sessionID: session.id, panel: "n", props: ["a": .string("b")], state: ["a": .string("b")], event: .string("open"), screenshot: picture)
        let checked = PanelCheckResult(
            tree: tree, error: PanelRunError(message: "m", at: date), stderr: "s", milliseconds: 1,
            approval: PanelApproval(panel: "n", path: "/f", hash: "h"), problem: .needsNewer, picture: Data([1]), pictureProblem: "p")
        let render = PanelRender(token: "t", tree: tree, state: ["a": .string("b")], width: 1, height: 2, appearance: .light)
        let answer = PanelRenderAnswerParams(token: "t", png: Data([1]), error: "e")
        let hello = Hello(
            protocolVersion: 211, clientKind: .mac, transport: "local", deviceName: "d", invitation: InvitationProof(id: "i", proof: "p"),
            token: "t", personTicket: String(repeating: "a", count: PersonTicket.hexLength), restartWhenIdle: true, minimumPeer: 160,
            drawsPanels: true)
        return try [
            "Hello": keys(hello),
            "PanelCheckParams": keys(check), "PanelCheckResult": keys(checked), "PanelPictureRequest": keys(picture),
            "PanelRender": keys(render), "PanelRenderAnswerParams": keys(answer),
        ]
    }
}
