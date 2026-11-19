import Foundation
@testable import PercolatorProtocol

/// Version 107's message field pins (#668): 97's plus `HostSettings.agentDefaults`, `cliDefaults`, `legacyAgentDefaults`.
extension WireSurfaceTests {
    static let messageFieldSurfaces107: [String: [String]] = messageFieldSurfaces97.merging([
        "HostSettings": [
            "agentDefaults", "appleModelAvailable", "autoName", "binaryPaths", "cliDefaults", "legacyAgentDefaults", "userShimsInstalled",
            "xcslotShims",
        ],
    ]) { _, added in added }

    /// The keys of 107's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields107() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let settings = HostSettings(
            autoName: .init(enabled: true, model: ["m"]), xcslotShims: true, userShimsInstalled: true, appleModelAvailable: true,
            binaryPaths: [.claude: "/c"], agentDefaults: [.claude: AgentSettings(model: "opus")],
            cliDefaults: [.claude: AgentSettings(model: "sonnet")], legacyAgentDefaults: AgentSettings(effort: "high"))
        return try ["HostSettings": keys(settings)]
    }
}
