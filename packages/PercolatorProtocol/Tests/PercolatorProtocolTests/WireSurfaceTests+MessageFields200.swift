import Foundation
@testable import PercolatorProtocol

/// Version 200's message field pins (#714): 199's plus `HostSettings.keepAwake`.
extension WireSurfaceTests {
    static let messageFieldSurfaces200: [String: [String]] = messageFieldSurfaces199.merging([
        "HostSettings": [
            "appleModelAvailable", "autoName", "browserPublicSites", "keepAwake", "maxLiveChildren", "name", "planApproval",
            "pushAwayAfterMinutes", "pushLockCountsAsAway", "simulatorServices", "userShimsInstalled", "xcslotShims", "xcslotSimBootCap",
            "xcslotSimBootCapAuto", "xcslotSimIdleShutdownMinutes", "xcslotSimIsolation",
        ],
    ]) { _, added in added }

    /// The keys of 200's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields200() throws -> [String: [String]] {
        let service = SimulatorServicesState.Service(
            id: "g", name: "G", effect: "e", memoryMB: 1, running: true, source: .shared, notInRuntime: ["l"], global: false, shared: true)
        var settings = HostSettings(
            autoName: .init(enabled: true, model: []), xcslotShims: true, planApproval: .allow, maxLiveChildren: 8,
            xcslotSimIsolation: true, xcslotSimIdleShutdownMinutes: 20, xcslotSimBootCap: 4, xcslotSimBootCapAuto: 2,
            simulatorServices: [service], keepAwake: true)
        settings.userShimsInstalled = true
        settings.appleModelAvailable = true
        settings.browserPublicSites = .allow
        settings.name = "Studio"
        settings.pushAwayAfterMinutes = 2
        settings.pushLockCountsAsAway = true
        let keys = (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(settings)) as? [String: Any])?.keys.sorted() ?? []
        return ["HostSettings": keys]
    }
}
