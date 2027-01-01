import Foundation
@testable import PercolatorProtocol

/// Version 272's message field pins (#1383): 271's plus a project's setup with an agent.
extension WireSurfaceTests {
    static let messageFieldSurfaces272: [String: [String]] = messageFieldSurfaces271.merging([
        "ProjectSetup": ["agentID", "answered", "dismissed"],
        "ProjectSetupTest": ["copied", "exitCode", "output", "passed", "problems", "seconds", "timedOut"],
    ]) { $1 }

    /// The keys of 272's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields272() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return try [
            "ProjectSetup": keys(ProjectSetup(dismissed: true, agentID: AgentID(host: browserTab.host, local: "a"), answered: true)),
            "ProjectSetupTest": keys(ProjectSetupTest(passed: false, exitCode: 1)),
        ]
    }
}
