import Foundation
@testable import PercolatorProtocol

/// Version 133's message field pins (#943): 132's plus `SessionSpawnParams.completion`.
extension WireSurfaceTests {
    static let messageFieldSurfaces133: [String: [String]] = messageFieldSurfaces132.merging([
        "SessionSpawnParams": ["base", "completion", "effort", "model", "projectRoot", "prompt", "provider", "sessionID"],
    ]) { _, added in added }

    /// The keys of 133's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields133() throws -> [String: [String]] {
        let spawn = SessionSpawnParams(
            sessionID: SessionID(host: HostID(rawValue: "h"), local: "s"), prompt: "p", base: "b", projectRoot: true,
            provider: ProviderID(rawValue: "claude"), model: "m", effort: "low", completion: "c"
        )
        let object = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(spawn)) as? [String: Any]
        return ["SessionSpawnParams": object?.keys.sorted() ?? []]
    }
}
