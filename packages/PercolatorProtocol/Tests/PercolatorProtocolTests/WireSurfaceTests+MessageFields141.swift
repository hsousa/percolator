import Foundation
@testable import PercolatorProtocol

/// Version 141's message field pins (#974): 140's plus `HostSettings.name`.
extension WireSurfaceTests {
    static let messageFieldSurfaces141: [String: [String]] = messageFieldSurfaces140.merging([
        "HostSettings": ["appleModelAvailable", "autoName", "browserPublicSites", "name", "userShimsInstalled", "xcslotShims"],
    ]) { _, added in added }

    /// The keys of 141's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields141() throws -> [String: [String]] {
        var settings = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true)
        settings.userShimsInstalled = true
        settings.appleModelAvailable = true
        settings.browserPublicSites = .allow
        settings.name = "Studio"
        let keys = (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(settings)) as? [String: Any])?.keys.sorted() ?? []
        return ["HostSettings": keys]
    }
}
