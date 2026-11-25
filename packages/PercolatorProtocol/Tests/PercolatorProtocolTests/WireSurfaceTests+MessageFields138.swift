import Foundation
@testable import PercolatorProtocol

/// Version 138's message field pins (#962): 137's plus `HostSettings.browserPublicSites`.
extension WireSurfaceTests {
    static let messageFieldSurfaces138: [String: [String]] = messageFieldSurfaces137.merging([
        "HostSettings": ["appleModelAvailable", "autoName", "browserPublicSites", "userShimsInstalled", "xcslotShims"],
    ]) { _, added in added }

    /// The keys of 138's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields138() throws -> [String: [String]] {
        var settings = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true)
        settings.userShimsInstalled = true
        settings.appleModelAvailable = true
        settings.browserPublicSites = .allow
        let keys = (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(settings)) as? [String: Any])?.keys.sorted() ?? []
        return ["HostSettings": keys]
    }
}
