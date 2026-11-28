import Foundation
@testable import PercolatorProtocol

/// Version 131's message field pins (#940): 129's plus `HostSettings.spawnBudget`.
extension WireSurfaceTests {
    static let messageFieldSurfaces131: [String: [String]] = messageFieldSurfaces129.merging([
        "HostSettings": ["appleModelAvailable", "autoName", "spawnBudget", "userShimsInstalled", "xcslotShims"],
    ]) { _, added in added }

    /// The keys of 131's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields131() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        var settings = HostSettingsWireTests.sample
        settings.planApproval = .ask  // 131-151 pinned `spawnBudget` here; 152 replaced it (#1069)
        return try ["HostSettings": keys(settings)]
    }
}
