import Foundation
@testable import PercolatorProtocol

/// Version 85's message field pins (#457): 84's plus `AgentSetProviderParams` and `HostSettings.binaryPaths`. The
/// `ProviderInfo` fields are pinned in `WireSurfaceProviderTests`.
extension WireSurfaceTests {
    static let messageFieldSurfaces85: [String: [String]] = messageFieldSurfaces84.merging([
        "AgentSetProviderParams": ["agentID", "clearConversation", "provider"],
        "HostSettings": ["appleModelAvailable", "autoName", "binaryPaths", "userShimsInstalled", "xcslotShims"],
    ]) { _, added in added }

    /// The keys of 85's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields85() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let settings = HostSettings(
            autoName: .init(enabled: true, model: ["m"]), xcslotShims: true, userShimsInstalled: true, appleModelAvailable: true,
            binaryPaths: [.claude: "/c"])
        return try [
            "AgentSetProviderParams": keys(AgentSetProviderParams(agentID: AgentID(host: HostID(rawValue: "h"), local: "a"), provider: .codex, clearConversation: true)),
            "HostSettings": keys(settings),
        ]
    }
}
