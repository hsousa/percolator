import Foundation
@testable import PercolatorProtocol

/// Version 280's message field pins (#1728): 279's plus the repositories used with an agent.
extension WireSurfaceTests {
    static let messageFieldSurfaces280: [String: [String]] = messageFieldSurfaces279.merging([
        "HostUsedRepositories": ["home", "repositories", "unchecked"],
        "HostUsedRepositoriesParams": ["includesGuarded"],
        "UsedRepository": ["path", "risk", "uses"],
        "UsedRepository.Use": ["conversations", "lastUsed", "provider"],
    ]) { $1 }

    /// The keys of 280's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields280() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            let object = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any]
            return object?.keys.sorted() ?? []
        }
        let use = UsedRepository.Use(provider: .codex, conversations: 1, lastUsed: Date(timeIntervalSince1970: 0))
        let repository = UsedRepository(path: "/a", uses: [use], risk: .iCloud)
        return [
            "HostUsedRepositories": try keys(HostUsedRepositories(home: "/h", repositories: [repository], unchecked: true)),
            "HostUsedRepositoriesParams": try keys(HostUsedRepositoriesParams(includesGuarded: true)),
            "UsedRepository": try keys(repository),
            "UsedRepository.Use": try keys(use),
        ]
    }
}
