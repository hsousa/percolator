import Foundation
@testable import PercolatorProtocol

/// Version 269's message field pins (#1725): 268's plus where a new project goes.
extension WireSurfaceTests {
    static let messageFieldSurfaces269: [String: [String]] = messageFieldSurfaces268.merging([
        "HostBrowseParams": ["path", "space"],
        "HostDestination": ["createsParent", "home", "parent", "path", "state"],
        "HostDestinationParams": ["name", "opened", "parent"],
    ]) { $1 }

    /// The keys of 269's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields269() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return try [
            "HostBrowseParams": keys(HostBrowseParams(path: "/", space: SpaceID(host: browserTab.host, local: "s"))),
            "HostDestination": keys(HostDestination(path: "/a/b", parent: "/a", home: "/h", state: .newFolder)),
            "HostDestinationParams": keys(HostDestinationParams(parent: "/a", name: "b", opened: "/")),
        ]
    }
}
