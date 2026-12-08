import Foundation
@testable import PercolatorProtocol

/// Version 181's message field pins (#1305): 180's plus `HostSettings.xcslotSimBootCap|xcslotSimBootCapAuto`.
extension WireSurfaceTests {
    static let messageFieldSurfaces181: [String: [String]] = messageFieldSurfaces180.merging([
        "HostSettings": [
            "appleModelAvailable", "autoName", "browserPublicSites", "maxLiveChildren", "name", "planApproval", "pushAwayAfterMinutes",
            "pushLockCountsAsAway", "userShimsInstalled", "xcslotShims", "xcslotSimBootCap", "xcslotSimBootCapAuto",
            "xcslotSimIdleShutdownMinutes", "xcslotSimIsolation",
        ],
    ]) { _, added in added }

    /// The keys of 181's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields181() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        var settings = HostSettings(
            autoName: .init(enabled: true, model: []), xcslotShims: true, planApproval: .allow, maxLiveChildren: 8,
            xcslotSimIsolation: true, xcslotSimIdleShutdownMinutes: 20, xcslotSimBootCap: 4, xcslotSimBootCapAuto: 2)
        settings.userShimsInstalled = true
        settings.appleModelAvailable = true
        settings.browserPublicSites = .allow
        settings.name = "Studio"
        settings.pushAwayAfterMinutes = 2
        settings.pushLockCountsAsAway = true
        return try ["HostSettings": keys(settings)]
    }
}
