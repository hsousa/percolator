import Foundation
@testable import PercolatorProtocol

/// Version 277's message field pins (#368): 276's plus creating a project.
extension WireSurfaceTests {
    static let messageFieldSurfaces277: [String: [String]] = messageFieldSurfaces276.merging([
        "ProjectCreateParams": ["git", "name", "parent", "space"],
    ]) { $1 }

    /// The keys of 277's new type, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields277() throws -> [String: [String]] {
        let params = ProjectCreateParams(name: "n", parent: "/", space: SpaceID(host: browserTab.host, local: "s"))
        let object = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(params)) as? [String: Any]
        return ["ProjectCreateParams": object?.keys.sorted() ?? []]
    }
}
