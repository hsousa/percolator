import Foundation
@testable import PercolatorProtocol

/// Version 144's message field pins (#1016): 143's plus `HostSettings.xcslotSimIsolation`.
extension WireSurfaceTests {
    static let messageFieldSurfaces144: [String: [String]] = messageFieldSurfaces143.merging([
        "HostSettings": [
            "appleModelAvailable", "autoName", "browserPublicSites", "name", "userShimsInstalled", "xcslotShims", "xcslotSimIsolation",
        ],
    ]) { _, added in added }

    /// The keys of 144's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields144() throws -> [String: [String]] {
        var settings = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, xcslotSimIsolation: true)
        settings.userShimsInstalled = true
        settings.appleModelAvailable = true
        settings.browserPublicSites = .allow
        settings.name = "Studio"
        let keys = (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(settings)) as? [String: Any])?.keys.sorted() ?? []
        return ["HostSettings": keys]
    }
}
