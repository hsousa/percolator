import Foundation
@testable import PercolatorProtocol

/// Version 201's message field pins (#1411): 200's plus `GitRemote` (`Project.remotes` is pinned with the snapshot fields).
extension WireSurfaceTests {
    static let messageFieldSurfaces201: [String: [String]] = messageFieldSurfaces200.merging([
        "GitRemote": ["name", "url"],
    ]) { _, added in added }

    /// The keys of 201's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields201() throws -> [String: [String]] {
        let keys = (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(GitRemote(name: "origin", url: "u"))) as? [String: Any])?.keys.sorted() ?? []
        return ["GitRemote": keys]
    }
}
