import Foundation
@testable import PercolatorProtocol

/// Version 146's message field pins (#1018): 145's plus `HostSettings.xcslotSimIdleShutdownMinutes`.
extension WireSurfaceTests {
    static let messageFieldSurfaces146: [String: [String]] = messageFieldSurfaces145.merging([
        "HostSettings": [
            "appleModelAvailable", "autoName", "browserPublicSites", "name", "userShimsInstalled", "xcslotShims",
            "xcslotSimIdleShutdownMinutes", "xcslotSimIsolation",
        ],
    ]) { _, added in added }

    /// The keys of 146's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields146() throws -> [String: [String]] {
        var settings = HostSettings(
            autoName: .init(enabled: true, model: []), xcslotShims: true, xcslotSimIsolation: true, xcslotSimIdleShutdownMinutes: 20)
        settings.userShimsInstalled = true
        settings.appleModelAvailable = true
        settings.browserPublicSites = .allow
        settings.name = "Studio"
        let keys = (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(settings)) as? [String: Any])?.keys.sorted() ?? []
        return ["HostSettings": keys]
    }
}
