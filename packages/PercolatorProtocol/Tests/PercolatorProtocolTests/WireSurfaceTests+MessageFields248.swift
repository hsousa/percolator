import Foundation
@testable import PercolatorProtocol

/// Version 248's message field pins (#1617): 247's plus the prompt New Session on an issue starts with.
extension WireSurfaceTests {
    static let messageFieldSurfaces248: [String: [String]] = messageFieldSurfaces247.merging([
        "HostSettings": ((messageFieldSurfaces247["HostSettings"] ?? []) + ["issuePrompt"]).sorted(),
    ]) { $1 }

    /// The keys of 248's changed type, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields248() throws -> [String: [String]] {
        let settings = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, issuePrompt: "x")
        let object = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(settings)) as? [String: Any]
        return ["HostSettings": try Set((messageFields243()["HostSettings"] ?? []) + (object?.keys.sorted() ?? [])).sorted()]
    }
}
