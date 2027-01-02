import Foundation
@testable import PercolatorProtocol

/// Version 278's message field pins (#1727): 277's plus the repositories in a folder.
extension WireSurfaceTests {
    static let messageFieldSurfaces278: [String: [String]] = messageFieldSurfaces277.merging([
        "HostRepositories": ["isPartial", "names", "path", "unchecked"],
        "HostRepositoriesParams": ["opened", "path"],
    ]) { $1 }

    /// The keys of 278's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields278() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            let object = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any]
            return object?.keys.sorted() ?? []
        }
        return [
            "HostRepositories": try keys(HostRepositories(path: "/a", names: ["b"], isPartial: true, unchecked: true)),
            "HostRepositoriesParams": try keys(HostRepositoriesParams(path: "/a", opened: "/")),
        ]
    }
}
