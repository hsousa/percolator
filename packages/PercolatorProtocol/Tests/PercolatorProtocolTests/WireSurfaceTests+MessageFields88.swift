import Foundation
@testable import PercolatorProtocol

/// Version 88's message field pins (#475): 87's plus `preview.open` (`PreviewOpenParams`) and `PreviewTab`.
extension WireSurfaceTests {
    static let messageFieldSurfaces88: [String: [String]] = messageFieldSurfaces87.merging([
        "PreviewOpenParams": ["path", "region", "sessionID"],
        "PreviewTab": ["id", "path"],
    ]) { _, added in added }

    /// The keys of 88's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields88() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return try [
            "PreviewOpenParams": keys(PreviewOpenParams(sessionID: Self.session.id, path: "a", region: .side)),
            "PreviewTab": keys(PreviewTab(id: PreviewTabID(host: Self.session.id.host, local: "p"), path: "a")),
        ]
    }
}
