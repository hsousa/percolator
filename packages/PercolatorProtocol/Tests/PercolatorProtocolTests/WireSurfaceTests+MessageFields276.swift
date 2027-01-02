import Foundation
@testable import PercolatorProtocol

/// Version 276's message field pins (#1731): 275's plus a setup that fails or is out of date.
extension WireSurfaceTests {
    static let messageFieldSurfaces276: [String: [String]] = messageFieldSurfaces275.merging([
        "ProjectSetup": ["agentID", "answered", "change", "dismissed", "dismissedChange", "failure", "missing"],
        "ProjectSetupChange": ["files", "id"],
        "ProjectSetupFileChange": ["kind", "path", "replacement"],
        "ProjectSetupFailure": ["command", "exitCode", "session"],
        "DismissSetupChangeParams": ["change", "projectID"],
        "RecordSetupParams": ["files", "sessionID", "toolFiles"],
    ]) { $1 }

    /// The keys of 276's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields276() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let host = browserTab.host
        let file = ProjectSetupFileChange(path: "a", kind: .replaced, replacement: "b")
        let change = ProjectSetupChange(id: "c", files: [file]), failure = ProjectSetupFailure(command: "make", session: "s", exitCode: 1)
        return try [
            "ProjectSetup": keys(ProjectSetup(
                dismissed: true, agentID: AgentID(host: host, local: "a"), answered: true, change: change, dismissedChange: "c", failure: failure,
                missing: [".env"])),
            "ProjectSetupChange": keys(change),
            "ProjectSetupFileChange": keys(file),
            "ProjectSetupFailure": keys(failure),
            "DismissSetupChangeParams": keys(DismissSetupChangeParams(projectID: ProjectID(host: host, local: "p"), change: "c")),
            "RecordSetupParams": keys(RecordSetupParams(sessionID: SessionID(host: host, local: "s"), files: [], toolFiles: [])),
        ]
    }
}
