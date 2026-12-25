import Foundation
@testable import PercolatorProtocol

/// Version 238's message field pins (#1569): 237's plus the choices a panel's program supplies for a prop.
extension WireSurfaceTests {
    static let messageFieldSurfaces238: [String: [String]] = messageFieldSurfaces237.merging([
        "PanelProp": ["ask", "choices", "default", "help", "kind", "label", "name", "options"],
        "PanelPropChoices": ["dependsOn"],
        "PanelCheckResult": [
            "approval", "error", "milliseconds", "options", "picture", "pictureProblem", "problem", "stderr", "tree", "warnings",
        ],
        "PanelChoicesAsk": ["form", "number"],
        "PanelChoicesParams": ["ask", "panel", "projectID", "prop", "sessionID", "values"],
        "PanelChoices": ["approval", "error", "options"],
    ]) { $1 }

    /// The keys of 238's new and changed types, every field set.
    static func messageFields238() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let option = PanelOption(value: "v", title: "t")
        let error = PanelRunError(message: "m", at: Date(timeIntervalSince1970: 0))
        let approval = PanelApproval(panel: "n", path: "/f", hash: "h")
        let tree = try PercolatorJSON.decoder().decode(PanelTree.self, from: Data(#"{"panelAPI":1,"body":{"kind":"loading"}}"#.utf8))
        let choices = PanelPropChoices(dependsOn: ["b"])
        return try [
            "PanelProp": keys(PanelProp(
                name: "a", defaultValue: .string(""), kind: .text, ask: true, label: "l", help: "h", options: [option], choices: choices)),
            "PanelPropChoices": keys(choices),
            "PanelCheckResult": keys(PanelCheckResult(
                tree: tree, error: error, stderr: "s", milliseconds: 1, approval: approval, problem: .needsNewer, picture: Data([1]),
                pictureProblem: "p", warnings: ["w"], options: [option])),
            "PanelChoicesAsk": keys(PanelChoicesAsk(form: "f", number: 1)),
            "PanelChoicesParams": keys(PanelChoicesParams(
                sessionID: session.id, projectID: session.projectID, panel: "p", prop: "a", values: ["b": .string("c")],
                ask: PanelChoicesAsk(form: "f", number: 1))),
            "PanelChoices": keys(PanelChoices(options: [option], error: error, approval: approval)),
        ]
    }
}
