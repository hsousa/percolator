import Foundation
@testable import PercolatorProtocol

/// Version 135's message field pins (#814): 134's plus `HostSettings.unavailableModels`.
extension WireSurfaceTests {
    static let messageFieldSurfaces135: [String: [String]] = messageFieldSurfaces134.merging([
        "HostSettings": ["appleModelAvailable", "autoName", "spawnBudget", "unavailableModels", "userShimsInstalled", "xcslotShims"],
    ]) { _, added in added }

    /// The keys of 135's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields135() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        var settings = HostSettingsWireTests.sample
        settings.planApproval = .ask  // 131-151 pinned `spawnBudget` here; 152 replaced it (#1069)
        settings.unavailableModels = [.claude: ["m"]]
        return try ["HostSettings": keys(settings)]
    }
}
