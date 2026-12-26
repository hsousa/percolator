import Foundation
@testable import PercolatorProtocol

/// Version 246's message field pins (#1621): 245's plus the name an agent gives the one it adds.
extension WireSurfaceTests {
    static let messageFieldSurfaces246: [String: [String]] = messageFieldSurfaces244.merging([
        "SessionSpawnParams": ["asAgent", "base", "completion", "effort", "model", "name", "projectID", "projectRoot", "prompt", "provider", "sessionID"],
    ]) { $1 }

    /// The keys of 246's changed type, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields246() throws -> [String: [String]] {
        let host = HostID(rawValue: "h")
        let params = SessionSpawnParams(
            sessionID: SessionID(host: host, local: "s"), prompt: "p", base: "b", projectRoot: true, provider: .codex, model: "m", effort: "low",
            completion: "c", projectID: ProjectID(host: host, local: "p"), asAgent: true, name: "n")
        let object = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(params)) as? [String: Any]
        return ["SessionSpawnParams": object?.keys.sorted() ?? []]
    }
}
